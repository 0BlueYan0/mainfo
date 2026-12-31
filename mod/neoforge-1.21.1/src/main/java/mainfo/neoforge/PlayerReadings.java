package mainfo.neoforge;

import com.mojang.authlib.GameProfile;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import mainfo.common.MainfoCore;
import mainfo.common.playtime.Reading;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.server.players.GameProfileCache;
import net.minecraft.stats.Stats;
import net.minecraft.world.level.storage.LevelResource;
import net.neoforged.neoforge.common.UsernameCache;
import net.neoforged.neoforge.common.util.FakePlayer;

/** What the game knows about how long players play. All of it only on the server thread. */
final class PlayerReadings {
    private PlayerReadings() {}

    /** @param leaving a player who is logging out and still in the list, or {@code null} */
    static List<Reading> of(List<ServerPlayer> players, ServerPlayer leaving) {
        List<Reading> readings = new ArrayList<>();
        for (ServerPlayer player : players) {
            if (player != leaving && !(player instanceof FakePlayer)) {
                readings.add(of(player));
            }
        }
        return readings;
    }

    private static Reading of(ServerPlayer player) {
        return new Reading(
                GameText.ref(player),
                // Respawning makes a new player, with the view and the slot set anew.
                System.identityHashCode(player),
                player.level().dimension().location().toString(),
                player.getYRot(),
                player.getXRot(),
                player.getLastActionTime(),
                player.containerMenu != player.inventoryMenu,
                player.getInventory().selected,
                player.isPassenger(),
                player.getCamera() != player,
                player.getStats().getValue(Stats.CUSTOM.get(Stats.PLAY_TIME)));
    }

    /** Must be called before anybody can join, while the game writes none of the files. */
    static void readOld(MinecraftServer server, MainfoCore core) {
        Map<UUID, String> names;
        try {
            names = UsernameCache.getMap();
        } catch (RuntimeException e) {
            // Somebody has edited its file.
            Safe.LOG.warn("Cannot read the names NeoForge keeps, using those of the game", e);
            names = Map.of();
        }
        GameProfileCache profiles = server.getProfileCache();
        core.readOldTimes(server.getWorldPath(LevelResource.PLAYER_STATS_DIR), names,
                player -> profiles == null
                        ? null : profiles.get(player).map(GameProfile::getName).orElse(null));
    }
}
