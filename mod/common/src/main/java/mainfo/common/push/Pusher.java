package mainfo.common.push;

import com.google.gson.JsonElement;
import com.google.gson.JsonParser;
import java.io.Closeable;
import java.security.SecureRandom;
import java.time.Clock;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.CancellationException;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Future;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.Semaphore;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicLong;
import mainfo.common.Event;
import mainfo.common.GameBridge;
import mainfo.common.auth.DeviceStore;
import mainfo.common.auth.RateLimiter;
import mainfo.common.store.Skins;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Sends the notifications on threads of its own, so that a slow Bark server or a slow Apple holds up
 * neither the game nor the storing of events. A device has one notification on the way at a time, the
 * oldest it has waiting, so that they arrive in their order and the other threads are left to other
 * devices. Only one which waits out a failure of Apple lets the later ones pass.
 */
public final class Pusher implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Mainfo");
    private static final int THREADS = 4;
    private static final int CAPACITY = 200;
    private static final int PER_DEVICE = 20;
    /** So that the phones of one player cannot keep every thread. */
    private static final int THREADS_PER_PLAYER = 2;
    private static final int TIMEOUTS_BEFORE_PAUSE = 3;
    /** How often a device may go ahead of one that waits, before that one gets a turn. */
    private static final int PASSES = 10;
    private static final Duration PAUSE = Duration.ofMinutes(1);
    private static final int PER_MINUTE = 30;
    private static final int TESTS = 2;
    private static final Duration TEST_WAIT = Duration.ofSeconds(8);
    private static final Duration CLOSE_WAIT = Duration.ofSeconds(2);
    private static final List<Duration> RETRIES =
            List.of(Duration.ofSeconds(5), Duration.ofSeconds(30));
    /** What Apple asks for after a failure of its own. */
    private static final Duration SERVER_ERROR_WAIT = Duration.ofMinutes(15);
    /** How long Apple keeps a notification for a phone which is off. */
    private static final Duration KEPT = Duration.ofDays(1);
    /** That somebody joined is of no use later. */
    private static final Duration KEPT_JOIN = Duration.ofMinutes(10);

    public enum TestResult {
        SENT,
        /** As many tests as may wait are waiting. */
        BUSY,
        FAILED
    }

    /** How a message reaches Bark, which tests replace. */
    interface Transport {
        BarkClient.Result send(String address, Map<String, String> fields);
    }

    /**
     * @param due in {@link System#nanoTime}, later than now for another try
     * @param failedAt where it went when it failed and now waits after, or null
     * @param arrival  the place in the order of the events, which another try keeps
     * @param collapse the same for every try, so that Apple shows it once
     * @param serverFailed whether Apple failed once, after which it is tried once only
     * @param aside    waits out that failure, without holding back the later ones
     */
    private record Job(String device, UUID player, PushRules.Notification notification, int tries,
            long due, long arrival, PushTarget failedAt, String collapse, boolean serverFailed,
            boolean aside) {}

    /** What is known of the Bark of a device, in the order in which due ones are taken. */
    private enum Speed {
        ANSWERS,
        UNTRIED,
        /** The last answer did not come in time. */
        SLOW
    }

    private static final class Turn {
        /** When it was last sent to, counted in sends. 0 if never. */
        long served;
        /** Where the last answer came from, which the rest is about. Null before the first. */
        PushTarget target;
        Speed speed = Speed.UNTRIED;
        int timeouts;
        boolean paused;
        long pausedUntil;

        void forget() {
            target = null;
            speed = Speed.UNTRIED;
            timeouts = 0;
            paused = false;
        }
    }

    private final PushStore store;
    private final GameBridge game;
    private final Skins skins;
    private final UUID serverId;
    private final Transport transport;
    /** Null if the owner has no key for Apple. */
    private final ApnsClient apns;
    private final Duration serverErrorWait;
    private final PushCipher cipher = new PushCipher(new SecureRandom());
    private final Clock clock;
    private final List<Duration> retries;
    private final Duration pause;
    /** One thread is left to devices that are not known to be slow. */
    private final int slowThreads;
    private final PushRules rules;
    private final RateLimiter rate;
    /** Guards itself and the fields down to {@link #closed}. */
    private final List<Job> queue = new ArrayList<>();
    /** The devices being sent to which were slow when they were taken. */
    private final Set<String> slow = new HashSet<>();
    private final Set<String> busy = new HashSet<>();
    private final Map<UUID, Integer> sending = new HashMap<>();
    private final Map<String, Turn> turns = new HashMap<>();
    private long served;
    private int passes;
    /** Which end of the devices never sent to is next. */
    private boolean oldestNext;
    private final AtomicLong arrivals = new AtomicLong();
    private boolean closed;
    private final List<Thread> senders = new ArrayList<>();
    private final Semaphore testing = new Semaphore(TESTS);
    private final ThreadPoolExecutor testers;
    private final Set<Future<?>> waitingTests = ConcurrentHashMap.newKeySet();
    private volatile boolean testsStopped;

    /** @param apns null if there is no key for Apple */
    public Pusher(PushStore store, DeviceStore devices, GameBridge game, Skins skins,
            UUID serverId, Clock clock, BarkClient bark, ApnsClient apns) {
        this(store, devices, game, skins, serverId, clock, bark, apns, RETRIES, PAUSE, THREADS,
                SERVER_ERROR_WAIT);
    }

    Pusher(PushStore store, DeviceStore devices, GameBridge game, Skins skins, UUID serverId,
            Clock clock, Transport transport, List<Duration> retries, Duration pause, int threads) {
        this(store, devices, game, skins, serverId, clock, transport, null, retries, pause,
                threads, SERVER_ERROR_WAIT);
    }

    Pusher(PushStore store, DeviceStore devices, GameBridge game, Skins skins, UUID serverId,
            Clock clock, Transport transport, ApnsClient apns, List<Duration> retries,
            Duration pause, int threads, Duration serverErrorWait) {
        this.apns = apns;
        this.serverErrorWait = serverErrorWait;
        this.clock = clock;
        this.store = store;
        this.game = game;
        this.skins = skins;
        this.serverId = serverId;
        this.transport = transport;
        this.retries = retries;
        this.pause = pause;
        this.slowThreads = Math.max(1, threads - 1);
        this.rules = new PushRules(store, devices, game, serverId, clock);
        this.rate = new RateLimiter(PER_MINUTE, Duration.ofMinutes(1), clock);
        devices.onRevoke(device -> store.remove(device.id()));
        store.onPut(this::forgetAnOldAddress);
        // Devices that are gone without that, such as with a broken file of devices.
        for (PushStore.Settings settings : store.all()) {
            if (devices.list(settings.player()).stream()
                    .noneMatch(d -> d.id().equals(settings.device()))) {
                store.remove(settings.device());
            }
        }
        this.testers = new ThreadPoolExecutor(TESTS, TESTS, 30, TimeUnit.SECONDS,
                new LinkedBlockingQueue<>(), task -> daemon(task, "mainfo-push-test"));
        testers.allowCoreThreadTimeOut(true);
        for (int i = 0; i < threads; i++) {
            Thread sender = daemon(this::run, "mainfo-push");
            senders.add(sender);
            sender.start();
        }
    }

    private static Thread daemon(Runnable task, String name) {
        Thread thread = new Thread(task, name);
        thread.setDaemon(true);
        return thread;
    }

    public PushStore store() {
        return store;
    }

    Duration serverErrorWait() {
        return serverErrorWait;
    }

    /** The way of Apple, if the owner has a key for it. */
    public Optional<ApnsClient> apns() {
        return Optional.ofNullable(apns);
    }

    /** False for a phone of Apple while the server has no key. */
    private boolean canSend(PushTarget target) {
        return target instanceof PushTarget.Bark || apns != null;
    }

    /** Takes a stored event. Does not wait for the network. */
    public void offer(Event event) {
        for (PushRules.Delivery delivery : rules.apply(event)) {
            if (rate.tryAcquire(delivery.device())) {
                store.get(delivery.device())
                        .filter(settings -> canSend(settings.target()))
                        .ifPresent(settings -> add(new Job(delivery.device(), settings.player(),
                                delivery.notification(), 0, System.nanoTime(),
                                arrivals.getAndIncrement(), null, UUID.randomUUID().toString(),
                                false, false)));
            }
        }
    }

    /** Sends one notification and waits for the answer. */
    public TestResult test(PushTarget target, String language) {
        if (!canSend(target)) {
            return TestResult.FAILED;
        }
        // Before a place is taken, which a failure here would never give back.
        Callable<Boolean> send = testSend(target, language);
        if (!testing.tryAcquire()) {
            return TestResult.BUSY;
        }
        Future<Boolean> sent;
        try {
            sent = testers.submit(() -> {
                try {
                    return send.call();
                } finally {
                    testing.release();
                }
            });
        } catch (RejectedExecutionException closing) {
            testing.release();
            return TestResult.FAILED;
        }
        waitingTests.add(sent);
        // Stopped while it was being handed over.
        if (testsStopped) {
            sent.cancel(true);
        }
        try {
            // Looking up a name has no time limit of its own.
            return sent.get(TEST_WAIT.toMillis(), TimeUnit.MILLISECONDS)
                    ? TestResult.SENT : TestResult.FAILED;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return TestResult.FAILED;
        } catch (ExecutionException | TimeoutException | CancellationException e) {
            return TestResult.FAILED;
        } finally {
            waitingTests.remove(sent);
        }
    }

    /** What sends the test and says whether it was taken. */
    private Callable<Boolean> testSend(PushTarget target, String language) {
        String title = game.serverName();
        String body = language.equals("zh-Hant") ? "通知設定好了" : "Notifications work";
        if (target instanceof PushTarget.Bark bark) {
            Map<String, String> fields =
                    fields(title, body, null, "mainfo://feed?s=" + serverId);
            return () -> transport.send(bark.url(), fields) == BarkClient.Result.SENT;
        }
        PushTarget.Apple apple = (PushTarget.Apple) target;
        byte[] payload = cipher.payload(apple, language,
                new PushCipher.Content("test", title, body, serverId, null, null, null));
        long expiration = (clock.millis() + KEPT_JOIN.toMillis()) / 1000;
        return () -> apns.send(apple.token(), UUID.randomUUID().toString(), expiration, payload)
                == ApnsClient.Result.SENT;
    }

    /**
     * Answers the tests that are waiting, so that closing the HTTP server does not wait for them.
     * No test is sent after this.
     */
    public void stopTests() {
        testsStopped = true;
        // Before their threads are interrupted, which could end one with an answer.
        waitingTests.forEach(test -> test.cancel(true));
        testers.shutdownNow();
    }

    private Map<String, String> fields(String title, String body, UUID about, String link) {
        Map<String, String> fields = new LinkedHashMap<>();
        fields.put("title", title);
        fields.put("body", body);
        fields.put("group", game.serverName());
        String skin = about == null ? null : skin(about);
        if (skin != null) {
            fields.put("icon", "https://mc-heads.net/avatar/" + skin + "/180");
        }
        fields.put("url", link);
        return fields;
    }

    /** The hash of the skin, or null if it is not known. */
    private String skin(UUID player) {
        JsonElement skin = JsonParser.parseString(skins.listing().json())
                .getAsJsonObject().getAsJsonObject("skins").get(player.toString());
        return skin == null ? null : skin.getAsString();
    }

    private void add(Job job) {
        synchronized (queue) {
            if (closed) {
                return;
            }
            if (!makeRoom(job)) {
                return;
            }
            // In the order of arrival, so another try goes back ahead of what came later.
            int at = queue.size();
            while (at > 0 && queue.get(at - 1).arrival() > job.arrival()) {
                at--;
            }
            queue.add(at, job);
            queue.notifyAll();
        }
    }

    /**
     * A device only pushes out its own notifications, and private messages last. When the whole
     * queue is full, the device with the most waiting loses one, so that a few devices cannot push
     * out the others. Those which wait out a failure of Apple are counted by themselves, with
     * limits of the same size, as they stay far longer and would leave no room for the next ones.
     *
     * @return false if the new one is the one to drop
     */
    private boolean makeRoom(Job job) {
        Map<String, Integer> held = new HashMap<>();
        int total = 0;
        for (Job waiting : queue) {
            if (waiting.aside() == job.aside()) {
                held.merge(waiting.device(), 1, Integer::sum);
                total++;
            }
        }
        int mine = held.merge(job.device(), 1, Integer::sum);
        boolean ownFull = mine > PER_DEVICE;
        if (!ownFull && total < CAPACITY) {
            return true;
        }
        LOG.warn("Too many notifications are waiting, one is dropped");
        Job other = null;
        Job secret = null;
        for (Job waiting : queue) {
            if (waiting.aside() != job.aside()
                    || ownFull && !waiting.device().equals(job.device())) {
                continue;
            }
            int count = held.get(waiting.device());
            if (!waiting.notification().isPrivate()) {
                if (other == null || count > held.get(other.device())) {
                    other = waiting;
                }
            } else if (secret == null || count > held.get(secret.device())) {
                secret = waiting;
            }
        }
        if (!job.notification().isPrivate()) {
            if (other == null || mine > held.get(other.device())) {
                return false;
            }
            queue.remove(other);
        } else {
            queue.remove(other != null ? other : secret);
        }
        return true;
    }

    /**
     * The next one that is due, of the device whose turn it is. Null when there is nothing more to
     * do.
     */
    private Job take() {
        synchronized (queue) {
            while (true) {
                long now = System.nanoTime();
                long wait = Long.MAX_VALUE;
                List<Job> ready = new ArrayList<>();
                Set<String> seen = new HashSet<>();
                for (Job job : queue) {
                    // Not the oldest of its device while it waits out a failure of Apple.
                    if (job.aside()) {
                        long left = delay(job, now);
                        if (left > 0) {
                            wait = Math.min(wait, left);
                            continue;
                        }
                    }
                    // Only the oldest of a device, even while that one waits for another try.
                    if (!seen.add(job.device()) || busy.contains(job.device())
                            || sending.getOrDefault(job.player(), 0) >= THREADS_PER_PLAYER) {
                        continue;
                    }
                    Turn turn = turn(job.device());
                    if (turn.speed == Speed.SLOW && slow.size() >= slowThreads) {
                        continue;
                    }
                    long left = delay(job, now);
                    if (left > 0) {
                        wait = Math.min(wait, left);
                    } else {
                        ready.add(job);
                    }
                }
                if (!ready.isEmpty()) {
                    Job next = choose(ready);
                    // Not remove(next), which would take an equal one that is older.
                    queue.remove(indexOf(next));
                    busy.add(next.device());
                    sending.merge(next.player(), 1, Integer::sum);
                    Turn turn = turn(next.device());
                    turn.served = ++served;
                    if (turn.speed == Speed.SLOW) {
                        slow.add(next.device());
                    }
                    return next;
                }
                if (closed && queue.isEmpty()) {
                    return null;
                }
                try {
                    if (wait == Long.MAX_VALUE) {
                        queue.wait();
                    } else {
                        TimeUnit.NANOSECONDS.timedWait(queue, wait);
                    }
                } catch (InterruptedException e) {
                    // Only close() ends these threads.
                }
            }
        }
    }

    /**
     * A device that answers goes before one never tried, and that one before a slow one. Among
     * equals, the one not sent to for the longest time. Now and then the one that was passed over
     * for the longest time goes instead, or it could wait forever.
     */
    private Job choose(List<Job> ready) {
        // Only devices never sent to are equal in both. Nobody knows which of them are slow, so
        // the newest and the oldest take turns: a new message does not wait for every one before
        // it, nor a waiting one for every one after it. One with many on both sides still waits.
        boolean oldest = oldestNext;
        Job best = Collections.min(ready, Comparator
                .comparing((Job job) -> turn(job.device()).speed)
                .thenComparingLong(job -> turn(job.device()).served)
                .thenComparingLong(job -> oldest ? job.arrival() : -job.arrival()));
        Speed speed = turn(best.device()).speed;
        Optional<Job> passedOver = ready.stream()
                .filter(job -> turn(job.device()).speed.compareTo(speed) > 0)
                .min(Comparator.comparingLong((Job job) -> turn(job.device()).served)
                        .thenComparingLong(Job::arrival));
        if (passedOver.isPresent() && ++passes > PASSES) {
            passes = 0;
            return passedOver.get();
        }
        if (turn(best.device()).served == 0) {
            oldestNext = !oldestNext;
        }
        return best;
    }

    /** How long until it may be sent. */
    private long delay(Job job, long now) {
        // The wait after a failure of one address says nothing about another one.
        long left = job.failedAt() == null || hasTarget(job.device(), job.failedAt())
                ? job.due() - now : 0;
        Turn turn = turn(job.device());
        return turn.paused ? Math.max(left, turn.pausedUntil - now) : left;
    }

    private int indexOf(Job job) {
        for (int i = 0; ; i++) {
            if (queue.get(i) == job) {
                return i;
            }
        }
    }

    private Turn turn(String device) {
        return turns.computeIfAbsent(device, id -> new Turn());
    }

    /** A device to which sending keeps timing out rests, and its notifications wait. */
    private void record(String device, PushTarget target, boolean timedOut) {
        synchronized (queue) {
            // The address was changed while this was on the way.
            if (!hasTarget(device, target)) {
                return;
            }
            Turn turn = turn(device);
            turn.target = target;
            if (!timedOut) {
                turn.speed = Speed.ANSWERS;
                turn.timeouts = 0;
                return;
            }
            turn.speed = Speed.SLOW;
            if (++turn.timeouts >= TIMEOUTS_BEFORE_PAUSE) {
                turn.timeouts = 0;
                turn.paused = true;
                turn.pausedUntil = System.nanoTime() + pause.toNanos();
            }
        }
    }

    /** What was found out about an address says nothing about another one. */
    private void forgetAnOldAddress(String device) {
        synchronized (queue) {
            Turn turn = turns.get(device);
            if (turn != null && turn.target != null && !hasTarget(device, turn.target)) {
                turn.forget();
                queue.notifyAll();
            }
        }
    }

    private boolean hasTarget(String device, PushTarget target) {
        return store.get(device).map(settings -> settings.target().equals(target)).orElse(false);
    }

    private void run() {
        for (Job job = take(); job != null; job = take()) {
            try {
                send(job);
            } catch (Throwable e) {
                // Errors too, or this thread would be lost. Without the message of the exception,
                // which could quote a private message or the address.
                LOG.error("Cannot send a notification: {}", e.getClass().getName());
            } finally {
                synchronized (queue) {
                    busy.remove(job.device());
                    slow.remove(job.device());
                    sending.merge(job.player(), -1, (held, less) -> held + less == 0
                            ? null : held + less);
                    queue.notifyAll();
                }
            }
        }
    }

    private void send(Job job) {
        PushStore.Settings settings = store.get(job.device()).orElse(null);
        if (settings == null || !canSend(settings.target()) || !rules.mayReceive(settings)) {
            return;
        }
        if (settings.target() instanceof PushTarget.Bark bark) {
            sendBark(job, bark);
        } else {
            sendApple(job, (PushTarget.Apple) settings.target(), settings.language());
        }
    }

    private void sendBark(Job job, PushTarget.Bark target) {
        PushRules.Notification notification = job.notification();
        BarkClient.Result result = transport.send(target.url(), fields(notification.title(),
                notification.body(), notification.about(), notification.link()));
        record(job.device(), target, result == BarkClient.Result.TIMED_OUT);
        switch (result) {
            case KEY_GONE -> {
                LOG.info("Bark no longer knows the key of device {}", job.device());
                store.markFailed(job.device(), target);
            }
            case UNREACHABLE, TIMED_OUT -> retry(job, target);
            case REFUSED -> LOG.debug("Bark refused a notification for device {}", job.device());
            case SENT -> { }
        }
    }

    private void sendApple(Job job, PushTarget.Apple target, String language) {
        PushRules.Notification notification = job.notification();
        Duration kept = notification.type().equals("join") ? KEPT_JOIN : KEPT;
        long expires = notification.time() + kept.toMillis();
        if (clock.millis() >= expires) {
            return;
        }
        byte[] payload = cipher.payload(target, language, new PushCipher.Content(
                notification.type(), notification.title(), notification.body(), serverId,
                notification.about(), skin(notification.about()), notification.seq()));
        ApnsClient.Result result =
                apns.send(target.token(), job.collapse(), expires / 1000, payload);
        record(job.device(), target, result == ApnsClient.Result.TIMED_OUT);
        switch (result) {
            case DEVICE_GONE -> {
                LOG.info("Apple no longer knows the phone of device {}", job.device());
                store.markFailed(job.device(), target);
            }
            case UNREACHABLE, TIMED_OUT -> retry(job, target);
            case BUSY -> {
                if (job.tries() < retries.size()) {
                    later(job, target, job.tries() + 1, retries.get(retries.size() - 1),
                            job.serverFailed(), false);
                }
            }
            case SERVER_ERROR -> {
                if (!job.serverFailed()) {
                    later(job, target, job.tries(), serverErrorWait, true, true);
                }
            }
            case OWNER, REFUSED ->
                    LOG.debug("Apple refused a notification for device {}", job.device());
            case SENT -> { }
        }
    }

    /** After no connection, which holds back the later ones of the device and so keeps the order. */
    private void retry(Job job, PushTarget target) {
        if (job.tries() < retries.size()) {
            later(job, target, job.tries() + 1, retries.get(job.tries()), job.serverFailed(), false);
        } else {
            LOG.debug("Gave up a notification for device {}", job.device());
        }
    }

    private void later(Job job, PushTarget failedAt, int tries, Duration wait,
            boolean serverFailed, boolean aside) {
        add(new Job(job.device(), job.player(), job.notification(), tries,
                System.nanoTime() + wait.toNanos(), job.arrival(), failedAt, job.collapse(),
                serverFailed, aside));
    }

    /** Sends what is waiting for a moment, then drops the rest so the game server can stop. */
    @Override
    public void close() {
        synchronized (queue) {
            if (closed) {
                return;
            }
            closed = true;
            long now = System.nanoTime();
            queue.removeIf(job -> delay(job, now) > 0);
            queue.notifyAll();
        }
        stopTests();
        long end = System.nanoTime() + CLOSE_WAIT.toNanos();
        try {
            for (Thread sender : senders) {
                long left = TimeUnit.NANOSECONDS.toMillis(end - System.nanoTime());
                if (left > 0) {
                    sender.join(left);
                }
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        synchronized (queue) {
            if (!queue.isEmpty()) {
                LOG.warn("Stopped before {} notifications were sent", queue.size());
                queue.clear();
            }
            queue.notifyAll();
        }
    }
}
