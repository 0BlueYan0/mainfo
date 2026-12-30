package mainfo.common.push;

import java.io.Closeable;
import java.time.Duration;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import java.util.function.LongSupplier;
import mainfo.common.Event;
import mainfo.common.GameBridge;
import mainfo.common.auth.DeviceStore;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Wakes the widgets when something has changed, on a thread of its own. There is nothing to queue:
 * what Apple gets says nothing, and the widget then asks for itself. So a phone only has a change
 * which was not sent yet, or none.
 */
public final class WidgetPusher implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Mainfo");
    /** Apple gives widgets a budget, so a phone is not woken more often than this. */
    private static final Duration INTERVAL = Duration.ofMinutes(5);
    private static final int ATTEMPTS = 3;
    private static final Duration SAVE = Duration.ofHours(1);
    /** How long stopping the server may wait for the last wake-up. */
    private static final Duration LAST_WAIT = Duration.ofSeconds(2);
    private static final Duration LAST_AGAIN = Duration.ofMillis(100);

    private final WidgetStore store;
    private final GameBridge game;
    /** Null if the owner has no key for Apple. */
    private final ApnsClient apns;
    private final LongSupplier nanos;
    /** Guards itself and the fields down to {@link #settled}. */
    private final Object lock = new Object();
    /** The devices with a change which was not sent, and how often sending it has failed. */
    private final Map<String, Integer> pending = new LinkedHashMap<>();
    /**
     * When the next may be sent, by device and by token, so that registering again or pairing again
     * does not shorten the wait.
     */
    private final Map<String, Long> notBefore = new HashMap<>();
    private boolean stopped;
    private long asked;
    private long settled;
    private Thread sender;
    /** Sends the last wake-ups. Null before the server stops. */
    private Thread farewell;
    /** The {@link System#nanoTime} at which stopping no longer waits for it. */
    private long farewellEnd;
    private boolean closed;

    /** @param apns null if there is no key for Apple, with which nothing is ever sent */
    public WidgetPusher(WidgetStore store, DeviceStore devices, GameBridge game, ApnsClient apns) {
        this(store, devices, game, apns, System::nanoTime);
    }

    WidgetPusher(WidgetStore store, DeviceStore devices, GameBridge game, ApnsClient apns,
            LongSupplier nanos) {
        this.store = store;
        this.game = game;
        this.apns = apns;
        this.nanos = nanos;
        devices.onRevoke(device -> store.remove(device.id()));
        // Devices that are gone without that, such as with a broken file of devices.
        for (WidgetStore.Registration registration : store.all()) {
            if (devices.list(registration.player()).stream()
                    .noneMatch(d -> d.id().equals(registration.device()))) {
                store.remove(registration.device());
            }
        }
        if (apns != null) {
            sender = daemon(this::run, "mainfo-widgets");
            sender.start();
        }
    }

    public WidgetStore store() {
        return store;
    }

    /** Takes a stored event. Waits for neither the network nor the disk. */
    public void offer(Event event) {
        if (apns == null || !isChange(event)) {
            return;
        }
        List<WidgetStore.Registration> registered = store.all();
        synchronized (lock) {
            if (stopped) {
                return;
            }
            registered.forEach(r -> pending.putIfAbsent(r.device(), 0));
            lock.notifyAll();
        }
    }

    private static boolean isChange(Event event) {
        return switch (event.type()) {
            case JOIN, LEAVE, DEATH, ADVANCEMENT, QUEST, SERVER_START -> true;
            // Chat is not shown by a widget. The stop is told by the last wake-up, which is later.
            case CHAT, MSG, SERVER_STOP -> false;
        };
    }

    private void run() {
        long nextSave = nanos.getAsLong() + SAVE.toNanos();
        while (true) {
            String device = null;
            int failures = 0;
            boolean save = false;
            synchronized (lock) {
                if (stopped) {
                    return;
                }
                long now = nanos.getAsLong();
                notBefore.values().removeIf(time -> time - now <= 0);
                long wait = nextSave - now;
                if (wait <= 0) {
                    save = true;
                    nextSave = now + SAVE.toNanos();
                } else {
                    for (Iterator<Map.Entry<String, Integer>> waiting =
                            pending.entrySet().iterator(); waiting.hasNext(); ) {
                        Map.Entry<String, Integer> next = waiting.next();
                        long left = delay(next.getKey(), now);
                        if (left <= 0) {
                            device = next.getKey();
                            failures = next.getValue();
                            waiting.remove();
                            break;
                        }
                        wait = Math.min(wait, left);
                    }
                    if (device == null) {
                        settled = asked;
                        lock.notifyAll();
                        try {
                            TimeUnit.NANOSECONDS.timedWait(lock, wait);
                        } catch (InterruptedException e) {
                            // Only close() ends this thread.
                        }
                        continue;
                    }
                }
            }
            try {
                if (save) {
                    store.expire(true);
                } else {
                    send(device, failures);
                }
            } catch (Throwable e) {
                // Errors too, or this thread would be lost. Without the message, which could quote
                // the token.
                LOG.error("Cannot wake a widget: {}", e.getClass().getName());
            }
        }
    }

    private long delay(String device, long now) {
        long left = left("device " + device, now);
        String token = store.get(device).map(WidgetStore.Registration::token).orElse(null);
        return token == null ? left : Math.max(left, left("token " + token, now));
    }

    private long left(String key, long now) {
        Long time = notBefore.get(key);
        return time == null ? 0 : time - now;
    }

    private void send(String device, int failures) {
        store.expire(false);
        WidgetStore.Registration registration = store.get(device).orElse(null);
        if (registration == null) {
            return;
        }
        ApnsClient.Result result;
        try {
            // Asked now, as it can change while a change waits.
            if (!game.isAllowed(registration.player())) {
                return;
            }
            if (!begin(registration)) {
                return;
            }
            result = apns.wakeWidgets(registration.token());
        } catch (Throwable e) {
            LOG.error("Cannot wake a widget: {}", e.getClass().getName());
            begin(registration);
            result = ApnsClient.Result.SERVER_ERROR;
        }
        switch (result) {
            case BUSY, SERVER_ERROR, UNREACHABLE, TIMED_OUT -> {
                synchronized (lock) {
                    if (failures + 1 < ATTEMPTS) {
                        pending.put(device, failures + 1);
                    } else {
                        // A change which came meanwhile is still there, and counts anew.
                        LOG.debug("Gave up waking the widgets of device {}", device);
                    }
                }
            }
            default -> answered(registration, result);
        }
    }

    /** Starts the wait of the next one. False if the server is stopping. */
    private boolean begin(WidgetStore.Registration registration) {
        synchronized (lock) {
            if (stopped) {
                return false;
            }
            long next = nanos.getAsLong() + INTERVAL.toNanos();
            notBefore.put("device " + registration.device(), next);
            notBefore.put("token " + registration.token(), next);
            return true;
        }
    }

    /** What an answer says about the phone, whenever it was sent. */
    private void answered(WidgetStore.Registration registration, ApnsClient.Result result) {
        if (result == ApnsClient.Result.DEVICE_GONE) {
            LOG.info("Apple no longer knows the widgets of device {}", registration.device());
            store.remove(registration.device(), registration.token());
        } else if (result != ApnsClient.Result.SENT) {
            LOG.debug("Cannot wake the widgets of device {}", registration.device());
        }
    }

    /** Ends the usual wake-ups, which would let a widget ask while the server is stopping. */
    public void hold() {
        synchronized (lock) {
            stopped = true;
            pending.clear();
            lock.notifyAll();
        }
    }

    /**
     * Wakes every phone a last time, however recently it was woken, so that its widget finds the
     * server gone. Returns at once, and {@link #close} waits for it.
     *
     * @param untilRefusing returns once the server takes no more requests
     */
    public synchronized void farewell(Runnable untilRefusing) {
        hold();
        if (apns == null || farewell != null || closed || store.all().isEmpty()) {
            return;
        }
        farewellEnd = System.nanoTime() + LAST_WAIT.toNanos();
        farewell = daemon(() -> {
            untilRefusing.run();
            store.expire(false);
            // All at once, so that one without an answer holds up no other.
            List<Thread> last = new ArrayList<>();
            for (WidgetStore.Registration registration : store.all()) {
                Thread thread = daemon(() -> wakeLast(registration), "mainfo-widgets-last");
                thread.start();
                last.add(thread);
            }
            last.forEach(thread -> join(thread, farewellEnd));
        }, "mainfo-widgets-last");
        farewell.start();
    }

    /**
     * All phones share a connection, on which Apple may allow fewer requests at once than there are
     * phones, and only one before the first was answered. Those beyond fail as without a connection,
     * so they are tried again while there is time.
     */
    private void wakeLast(WidgetStore.Registration registration) {
        try {
            if (!game.isAllowed(registration.player())) {
                return;
            }
            while (System.nanoTime() - farewellEnd < 0) {
                ApnsClient.Result result = apns.wakeWidgets(registration.token());
                if (result != ApnsClient.Result.UNREACHABLE) {
                    answered(registration, result);
                    return;
                }
                Thread.sleep(LAST_AGAIN.toMillis());
            }
            LOG.debug("Cannot wake the widgets of device {}", registration.device());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        } catch (Throwable e) {
            LOG.error("Cannot wake a widget: {}", e.getClass().getName());
        }
    }

    private static void join(Thread thread, long end) {
        long left = TimeUnit.NANOSECONDS.toMillis(end - System.nanoTime());
        if (left > 0) {
            try {
                thread.join(left);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        }
    }

    /** Waits for the last wake-ups, but not past their time, and writes the open time. */
    @Override
    public synchronized void close() {
        if (closed) {
            return;
        }
        closed = true;
        hold();
        if (farewell != null) {
            join(farewell, farewellEnd);
        }
        if (apns != null) {
            store.expire(true);
        }
    }

    /** For tests, which turn the time by hand: waits until nothing is due any more. */
    void settle() {
        synchronized (lock) {
            long want = ++asked;
            lock.notifyAll();
            while (sender != null && !stopped && settled < want) {
                try {
                    lock.wait();
                } catch (InterruptedException e) {
                    throw new IllegalStateException(e);
                }
            }
        }
    }

    private static Thread daemon(Runnable task, String name) {
        Thread thread = new Thread(task, name);
        thread.setDaemon(true);
        return thread;
    }
}
