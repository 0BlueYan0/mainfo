package waypost.neoforge;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import net.minecraft.SharedConstants;
import net.neoforged.fml.ModList;
import net.neoforged.fml.loading.FMLPaths;
import net.neoforged.neoforgespi.language.IModFileInfo;
import waypost.common.quest.GameFiles;

/** Where the names and pictures of items are. Only the paths are collected here. */
final class ModFiles {
    private ModFiles() {}

    static GameFiles collect() {
        Path game = FMLPaths.GAMEDIR.get();
        List<Path> assets = new ArrayList<>();
        // In the order they were loaded. Mods inside the jar of another one are listed too.
        for (IModFileInfo mod : ModList.get().getModFiles()) {
            add(assets, mod.getFile().findResource("assets"));
        }
        // What the owner of the pack changes counts over the mods.
        add(assets, game.resolve("kubejs").resolve("assets"));
        return new GameFiles(SharedConstants.getCurrentVersion().getName(), game, assets);
    }

    private static void add(List<Path> assets, Path folder) {
        if (Files.isDirectory(folder)) {
            assets.add(folder);
        }
    }
}
