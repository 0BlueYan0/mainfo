package mainfo.common.playtime;

import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

/**
 * Tells from one reading to the next who is at the controls. Moving, swinging, digging and using
 * an item are left out, as water moves a player and a held mouse button does the rest.
 */
final class Watcher {
    /** The last reading of everyone who was online then. */
    private Map<UUID, Reading> last = new HashMap<>();
    /** Who talked since. */
    private final Set<UUID> spoke = new HashSet<>();

    /** Takes everyone who is online and returns those who did something since the last call. */
    Set<UUID> see(List<Reading> online) {
        Map<UUID, Reading> next = new HashMap<>();
        Set<UUID> active = new HashSet<>();
        for (Reading now : online) {
            UUID player = now.player().uuid();
            next.put(player, now);
            Reading before = last.get(player);
            if (before != null && (spoke.contains(player) || changed(before, now))) {
                active.add(player);
            }
        }
        last = next;
        spoke.clear();
        return active;
    }

    /** Ignored for someone not seen yet or gone, so that it does not count when they join. */
    void acted(UUID player) {
        if (last.containsKey(player)) {
            spoke.add(player);
        }
    }

    private static boolean changed(Reading before, Reading now) {
        // Respawning and changing the world set the view and the slot by themselves.
        if (before.body() != now.body() || !before.world().equals(now.world())) {
            return false;
        }
        // Without an open screen the game also renews lastAction for a mouse button held down.
        return turned(before, now)
                || now.lastAction() != before.lastAction() && now.menu()
                || now.slot() != before.slot();
    }

    private static boolean turned(Reading before, Reading now) {
        // A spectator is given the view of whom they watch, and their own again afterwards.
        if (before.watching() || now.watching()) {
            return false;
        }
        // A boat turns its riders sideways, and so may the vehicles of other mods.
        boolean sideways = !before.riding() && !now.riding()
                && Float.compare(before.yaw(), now.yaw()) != 0;
        return sideways || Float.compare(before.pitch(), now.pitch()) != 0;
    }
}
