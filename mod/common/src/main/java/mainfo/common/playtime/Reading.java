package mainfo.common.playtime;

import mainfo.common.PlayerRef;

/**
 * A player as they are at one moment. A change of {@code body} means they respawned, and
 * {@code lastAction} is only compared with the one of the reading before.
 */
public record Reading(PlayerRef player, int body, String world, float yaw, float pitch,
        long lastAction, boolean menu, int slot, boolean riding, boolean watching, int playTicks) {}
