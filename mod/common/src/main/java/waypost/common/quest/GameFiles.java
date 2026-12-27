package waypost.common.quest;

import java.nio.file.Path;
import java.util.List;

/**
 * Where the names and pictures of items can be read from. Finding out the paths reads nothing, so
 * it can be done while the game starts.
 *
 * @param gameVersion such as {@code 1.21.1}
 * @param gameDir     the folder of the server
 * @param assets      the {@code assets} folder of every mod, which can be inside a jar. Of two with
 *                    the same file the later one counts
 */
public record GameFiles(String gameVersion, Path gameDir, List<Path> assets) {
    public GameFiles {
        assets = List.copyOf(assets);
    }
}
