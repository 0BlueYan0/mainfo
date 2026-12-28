package mainfo.common.push;

import java.time.Clock;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.regex.Pattern;
import mainfo.common.Event;
import mainfo.common.EventType;
import mainfo.common.GameBridge;
import mainfo.common.GameText;
import mainfo.common.PlayerRef;
import mainfo.common.auth.DeviceStore;

/** Which devices hear of an event, and what their notification says. */
final class PushRules {
    private static final Duration FOLLOW_AGAIN = Duration.ofMinutes(5);

    /**
     * @param about     whose head is the picture
     * @param link      what tapping it opens in Bark
     * @param type      what it is about, as the app is told through Apple
     * @param seq       of the event
     * @param time      of the event
     */
    record Notification(String title, String body, UUID about, String link, String type, long seq,
            long time) {
        /** Dropped last when too much is waiting. */
        boolean isPrivate() {
            return type.equals("msg");
        }

        @Override
        public String toString() {
            // Title and body can be a private message.
            return "Notification[about=" + about + "]";
        }
    }

    record Delivery(String device, Notification notification) {}

    private record Followed(String device, UUID player) {}

    private final PushStore store;
    private final DeviceStore devices;
    private final GameBridge game;
    private final UUID serverId;
    private final Clock clock;
    private final GameText text = GameText.load();
    /** When a device last heard that a player joined. */
    private final Map<Followed, Long> joins = new ConcurrentHashMap<>();

    PushRules(PushStore store, DeviceStore devices, GameBridge game, UUID serverId, Clock clock) {
        this.store = store;
        this.devices = devices;
        this.game = game;
        this.serverId = serverId;
        this.clock = clock;
    }

    /** Also asked right before sending, as all of this can change while a notification waits. */
    boolean mayReceive(PushStore.Settings settings) {
        UUID player = settings.player();
        return !settings.failed()
                && devices.list(player).stream().anyMatch(d -> d.id().equals(settings.device()))
                && game.isAllowed(player)
                && game.onlinePlayers().stream().noneMatch(p -> p.uuid().equals(player));
    }

    List<Delivery> apply(Event event) {
        List<Delivery> deliveries = new ArrayList<>();
        if (event.player() == null) {
            return deliveries;
        }
        for (PushStore.Settings settings : store.all()) {
            // Nobody is told what they did themselves.
            if (!event.player().uuid().equals(settings.player()) && mayReceive(settings)) {
                Notification notification = notification(event, settings);
                if (notification != null) {
                    deliveries.add(new Delivery(settings.device(), notification));
                }
            }
        }
        return deliveries;
    }

    private Notification notification(Event event, PushStore.Settings settings) {
        PlayerRef who = event.player();
        boolean chinese = settings.language().equals("zh-Hant");
        return switch (event.type()) {
            case MSG -> settings.msg() && event.to() != null
                    && event.to().uuid().equals(settings.player())
                    ? about(who, event.text(), event) : null;
            case CHAT -> settings.mention() && mentions(event.text(), settings.player())
                    ? about(who, event.text(), event) : null;
            case JOIN -> settings.follow() && follows(settings, who.uuid())
                    ? about(who, chinese ? "上線了" : "joined", event) : null;
            case DEATH -> settings.death()
                    ? about(who, withoutName(chinese ? death(event) : event.text(), who.name()),
                            event) : null;
            case ADVANCEMENT -> settings.advancement() ? about(who, chinese
                    ? "達成成就：" + text.advancement(event.key(), event.text())
                    : "earned " + event.text(), event) : null;
            case QUEST -> settings.quest() ? about(who, chinese
                    ? "完成任務：" + (event.textZh() != null ? event.textZh() : event.text())
                    : "finished " + event.text(), event) : null;
            default -> null;
        };
    }

    private Notification about(PlayerRef who, String body, Event event) {
        String link = event.type() == EventType.MSG
                ? "mainfo://chat?s=" + serverId + "&p=" + who.uuid()
                : "mainfo://feed?s=" + serverId;
        String type = switch (event.type()) {
            case MSG -> "msg";
            case CHAT -> "mention";
            case JOIN -> "join";
            case DEATH -> "death";
            case ADVANCEMENT -> "advancement";
            default -> "quest";
        };
        return new Notification(
                who.name(), body, who.uuid(), link, type, event.seq(), event.time());
    }

    /** The whole name, not a part of a longer one. Chinese around it is no part of a name. */
    private boolean mentions(String message, UUID player) {
        // A name that was since seen on someone else now means them.
        if (message == null || devices.isOutdated(player)) {
            return false;
        }
        return devices.player(player)
                .map(ref -> Pattern.compile(
                        "(?<![A-Za-z0-9_])" + Pattern.quote(ref.name()) + "(?![A-Za-z0-9_])",
                        Pattern.CASE_INSENSITIVE).matcher(message).find())
                .orElse(false);
    }

    private boolean follows(PushStore.Settings settings, UUID player) {
        if (settings.followed().stream().noneMatch(p -> p.uuid().equals(player))) {
            return false;
        }
        long now = clock.millis();
        Followed followed = new Followed(settings.device(), player);
        Long last = joins.get(followed);
        if (last != null && now - last < FOLLOW_AGAIN.toMillis()) {
            return false;
        }
        joins.put(followed, now);
        return true;
    }

    /** The title says the name already. A text of another form stays as it is. */
    private static String withoutName(String text, String name) {
        if (text == null || name.isEmpty() || !text.startsWith(name)) {
            return text;
        }
        String rest = text.substring(name.length());
        String action = rest.stripLeading();
        // Without a space the name is only over between two Chinese words.
        boolean ends = action.length() < rest.length() || !rest.isEmpty()
                && Character.isIdeographic(name.codePointBefore(name.length()))
                && Character.isIdeographic(rest.codePointAt(0));
        return ends && !action.isEmpty() ? action : text;
    }

    private String death(Event event) {
        return text.death(event.key(), event.args(), event.text(),
                name -> name.equals(event.player().name())
                        || game.onlinePlayers().stream().anyMatch(p -> p.name().equals(name))
                        || devices.findPaired(name).isPresent());
    }
}
