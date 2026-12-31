package mainfo.neoforge;

import java.io.IOException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import mainfo.common.EventType;
import mainfo.common.MainfoConfig;
import mainfo.common.MainfoCore;
import net.minecraft.server.MinecraftServer;
import net.neoforged.api.distmarker.Dist;
import net.neoforged.fml.ModList;
import net.neoforged.fml.common.Mod;
import net.neoforged.fml.loading.FMLPaths;
import net.neoforged.neoforge.common.NeoForge;
import net.neoforged.neoforge.event.RegisterCommandsEvent;
import net.neoforged.neoforge.event.server.ServerStartedEvent;
import net.neoforged.neoforge.event.server.ServerStoppingEvent;

/** Server only: players do not install anything. */
@Mod(value = "mainfo", dist = Dist.DEDICATED_SERVER)
public final class MainfoMod {
    /** Everything that exists while Mainfo works. */
    record Running(MainfoCore core, MainfoConfig config, NeoForgeBridge bridge,
            DeviceQueue devices, MsgRouter router, ExecutorService discordThread,
            AutoCloseable quests, Runnable questTick) {}

    /** {@code null} before the server has started, and if Mainfo could not start. */
    private Running running;

    public MainfoMod() {
        new EventListeners(() -> running).register(NeoForge.EVENT_BUS);
        new MsgInterceptor(() -> running).register(NeoForge.EVENT_BUS);
        MainfoCommand command = new MainfoCommand(() -> running);
        NeoForge.EVENT_BUS.addListener(RegisterCommandsEvent.class,
                event -> command.register(event.getDispatcher()));
        NeoForge.EVENT_BUS.addListener(ServerStartedEvent.class,
                event -> Safe.run("start Mainfo", () -> start(event.getServer())));
        NeoForge.EVENT_BUS.addListener(ServerStoppingEvent.class,
                event -> Safe.run("stop Mainfo", this::stop));
    }

    private void start(MinecraftServer server) {
        MainfoConfig config =
                MainfoConfig.load(FMLPaths.CONFIGDIR.get().resolve("mainfo.properties"));
        ExecutorService discordThread = null;
        DiscordRelay discord = null;
        if (ModList.get().isLoaded("dcintegration")) {
            discordThread = Executors.newSingleThreadExecutor(task -> {
                Thread thread = new Thread(task, "mainfo-discord");
                thread.setDaemon(true);
                return thread;
            });
            discord = new DiscordRelay(MainfoMod.class.getClassLoader(), discordThread,
                    Safe.LOG::warn);
        }
        // Reads the player lists before the first request can arrive.
        NeoForgeBridge bridge = new NeoForgeBridge(server, discord);
        FtbQuests quests = quests(server);
        MainfoCore core;
        try {
            core = MainfoCore.start(FMLPaths.GAMEDIR.get().resolve("mainfo"), config, bridge,
                    quests, quests == null ? null : ModFiles.collect());
        } catch (IOException e) {
            Safe.LOG.error("Mainfo is off until the next start. Check that {}:{} is free.",
                    config.bind(), config.port(), e);
            if (discordThread != null) {
                discordThread.shutdown();
            }
            if (quests != null) {
                quests.close();
            }
            return;
        }
        Safe.run("read the play time from before", () -> PlayerReadings.readOld(server, core));
        DeviceQueue devices = new DeviceQueue(server::execute);
        running = new Running(core, config, bridge, devices,
                new MsgRouter(core::findPaired, core::recordMsg), discordThread,
                quests == null ? null : quests::close, quests == null ? () -> {} : quests::tick);
        if (quests != null) {
            quests.tell(core::record, core.quests()::title);
        }
        core.record(GameText.event(EventType.SERVER_START, null, null, null));
        Safe.LOG.info("Mainfo listens on {}:{}", config.bind(), core.port());
    }

    private void stop() {
        Running mainfo = running;
        if (mainfo == null) {
            return;
        }
        running = null;
        // Everybody is still here, and the time since the last look counts too.
        Safe.run("count the play time",
                () -> mainfo.core().seePlayers(mainfo.bridge().readings(null)));
        mainfo.core().record(GameText.event(EventType.SERVER_STOP, null, null, null));
        mainfo.bridge().close();
        mainfo.devices().close();
        if (mainfo.quests() != null) {
            // Before the server, whose requests may be waiting for them.
            Safe.run("stop reading quests", () -> close(mainfo.quests()));
        }
        if (mainfo.discordThread() != null) {
            mainfo.discordThread().shutdown();
        }
        mainfo.core().close();
    }

    private static void close(AutoCloseable closeable) {
        try {
            closeable.close();
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }

    /**
     * Null if the server has no quests. FTB Quests is not needed, and another version of it must
     * not keep the rest from working.
     */
    private static FtbQuests quests(MinecraftServer server) {
        if (!ModList.get().isLoaded("ftbquests") || !ModList.get().isLoaded("ftbteams")) {
            return null;
        }
        try {
            return FtbQuests.create(server);
        } catch (Throwable e) {
            Safe.LOG.error("Cannot use this version of FTB Quests, the app shows no quests", e);
            return null;
        }
    }
}
