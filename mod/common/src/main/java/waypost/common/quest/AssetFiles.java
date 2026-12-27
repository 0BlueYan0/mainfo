package waypost.common.quest;

import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.DirectoryStream;
import java.nio.file.FileSystem;
import java.nio.file.FileSystems;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * The {@code assets} folders of all mods as one, the way the game would read them. Open only while
 * something is looked up, as it holds the jars inside mods open.
 */
final class AssetFiles implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final Pattern NAMESPACE = Pattern.compile("[a-z0-9_.-]+");
    private static final Pattern PATH = Pattern.compile("[a-z0-9_.-]+(/[a-z0-9_.-]+)*");
    private static final int MAX_NESTING = 3;

    /** For each namespace its folders, the one that counts most last. */
    private final Map<String, List<Path>> folders = new HashMap<>();
    private final List<FileSystem> jars = new ArrayList<>();

    private AssetFiles() {}

    /**
     * @param roots   the {@code assets} folders, the one that counts most last
     * @param gameJar the jar of the game, which counts least, or null
     */
    static AssetFiles open(List<Path> roots, Path gameJar) {
        AssetFiles files = new AssetFiles();
        if (gameJar != null) {
            files.addJar(gameJar, 0);
        }
        for (Path root : roots) {
            // The jars a mod brings with it count less than the mod.
            Path mod = root.getParent();
            if (mod != null) {
                files.addNested(mod, 0);
            }
            files.addRoot(root);
        }
        return files;
    }

    private void addNested(Path mod, int depth) {
        Path nested = mod.resolve("META-INF").resolve("jarjar");
        if (depth >= MAX_NESTING || !Files.isDirectory(nested)) {
            return;
        }
        try (DirectoryStream<Path> found = Files.newDirectoryStream(nested, "*.jar")) {
            found.forEach(jar -> addJar(jar, depth + 1));
        } catch (IOException | RuntimeException e) {
            LOG.debug("Cannot list the jars inside {}", mod, e);
        }
    }

    private void addJar(Path jar, int depth) {
        try {
            FileSystem opened = FileSystems.newFileSystem(jar);
            jars.add(opened);
            addNested(opened.getPath("/"), depth);
            addRoot(opened.getPath("/assets"));
        } catch (IOException | RuntimeException e) {
            LOG.debug("Cannot open {}", jar.getFileName(), e);
        }
    }

    private void addRoot(Path root) {
        if (!Files.isDirectory(root)) {
            return;
        }
        try (DirectoryStream<Path> namespaces = Files.newDirectoryStream(root)) {
            for (Path folder : namespaces) {
                // Some file systems give folders in jars with a slash at the end.
                String name = folder.getFileName().toString().replace("/", "");
                if (NAMESPACE.matcher(name).matches() && Files.isDirectory(folder)) {
                    folders.computeIfAbsent(name, n -> new ArrayList<>()).add(folder);
                }
            }
        } catch (IOException | RuntimeException e) {
            LOG.debug("Cannot list {}", root, e);
        }
    }

    Iterable<String> namespaces() {
        return folders.keySet().stream().sorted().toList();
    }

    /** All files of this path, the one that counts most last. */
    List<Path> all(String namespace, String path) {
        List<Path> found = new ArrayList<>();
        // Mods choose these strings, which must not lead out of the folder.
        if (!PATH.matcher(path).matches() || path.contains("..") || namespace.contains("..")) {
            return found;
        }
        for (Path folder : folders.getOrDefault(namespace, List.of())) {
            Path file = folder.resolve(path);
            if (Files.isRegularFile(file)) {
                found.add(file);
            }
        }
        return found;
    }

    /** The content of the file that counts, or null if there is none of at most this size. */
    byte[] read(String namespace, String path, int limit) {
        List<Path> found = all(namespace, path);
        return found.isEmpty() ? null : content(found.get(found.size() - 1), limit);
    }

    static byte[] content(Path file, int limit) {
        try (InputStream in = Files.newInputStream(file)) {
            byte[] bytes = in.readNBytes(limit + 1);
            return bytes.length > limit ? null : bytes;
        } catch (IOException | RuntimeException e) {
            return null;
        }
    }

    @Override
    public void close() {
        for (FileSystem jar : jars) {
            try {
                jar.close();
            } catch (IOException | RuntimeException e) {
                LOG.debug("Cannot close a jar", e);
            }
        }
        jars.clear();
        folders.clear();
    }
}
