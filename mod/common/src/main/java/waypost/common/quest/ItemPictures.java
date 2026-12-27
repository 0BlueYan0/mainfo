package waypost.common.quest;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.awt.color.ColorSpace;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileSystems;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;
import javax.imageio.ImageIO;
import javax.imageio.ImageReadParam;
import javax.imageio.ImageReader;
import javax.imageio.ImageWriter;
import javax.imageio.stream.ImageInputStream;
import javax.imageio.stream.MemoryCacheImageInputStream;
import javax.imageio.stream.MemoryCacheImageOutputStream;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Pictures of items, found in the assets of the mods on a low priority thread and kept in a folder.
 * A picture is named after its content, so a name never stands for anything else and can never be
 * turned into a path.
 */
final class ItemPictures implements Closeable {
    /** The longest that closing waits for work that goes on, so that the server stops at once. */
    static final Duration CLOSE_WAIT = Duration.ofSeconds(1);
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final Pattern ITEM = Pattern.compile("([a-z0-9_.-]+):([a-z0-9_./-]+)");
    static final Pattern CODE = Pattern.compile("[0-9a-f]{32}");
    /** Folders of this kind are numbered anew on every start. */
    private static final Pattern NUMBER = Pattern.compile("(%23|#)[0-9]+(!|_(?=/))");
    private static final int MAX_ITEMS = 20_000;
    private static final int MAX_MODEL = 256 * 1024;
    private static final int MAX_TEXTURE = 2 * 1024 * 1024;
    private static final int MAX_WIDTH = 1024;
    private static final int MAX_HEIGHT = 16 * 1024;
    private static final int SIZE = 64;
    private static final int MAX_PICTURE = 64 * 1024;
    private static final int MAX_DEPTH = 16;
    private static final int LAYERS = 5;
    private static final Set<String> FLAT = Set.of("generated", "handheld");
    private static final List<String> SIDES = List.of("front", "side", "all", "top", "particle");

    private final Path dir;
    private final GameFiles files;
    private final ExecutorService worker = Executors.newSingleThreadExecutor(task -> {
        Thread thread = new Thread(task, "waypost-icons");
        thread.setDaemon(true);
        thread.setPriority(Thread.MIN_PRIORITY);
        return thread;
    });
    private final Map<String, byte[]> pictures = new ConcurrentHashMap<>();
    private volatile Map<String, String> codes = Map.of();
    private volatile boolean closed;
    private volatile int searches;

    // Only for the worker.
    /** Every item that was looked at, with "" for those without a picture. */
    private final Map<String, String> known = new LinkedHashMap<>();
    private final Set<String> wanted = new HashSet<>();
    private Path gameJar;
    private String gameHash = "";
    private String source;
    private boolean saveFailed;

    ItemPictures(Path dir, GameFiles files) {
        this.dir = dir;
        this.files = files;
    }

    /** Takes what an earlier start found. */
    void start() {
        run(() -> {
            source = fingerprint();
            load();
        });
    }

    /** From item ids to the names of their pictures. Another map once something was found. */
    Map<String, String> codes() {
        return codes;
    }

    /** The PNG of this name, or null. */
    byte[] picture(String code) {
        return pictures.get(code);
    }

    /** Looks for the pictures of these items, unless that has been done. */
    void request(Collection<String> items) {
        List<String> copy = List.copyOf(items);
        run(() -> {
            copy.forEach(item -> {
                if (wanted.size() < MAX_ITEMS) {
                    wanted.add(item);
                }
            });
            search();
        });
    }

    /** The jar of the game, with the pictures of its items. */
    void gameJar(Path jar, String hash) {
        run(() -> {
            gameJar = jar;
            gameHash = hash;
            source = fingerprint();
            known.clear();
            load();
            search();
        });
    }

    /** Waits until everything asked for has been looked at, for tests. */
    void settle() {
        try {
            worker.submit(() -> {}).get(60, TimeUnit.SECONDS);
        } catch (InterruptedException | ExecutionException | TimeoutException e) {
            throw new IllegalStateException(e);
        }
    }

    /** How many items this start had to look for, for tests. */
    int searches() {
        return searches;
    }

    void run(Runnable task) {
        try {
            worker.execute(() -> {
                try {
                    if (!closed) {
                        task.run();
                    }
                } catch (Throwable e) {
                    // Such as a Java without the classes for pictures.
                    LOG.warn("Cannot find the pictures of items: {}", e.toString());
                }
            });
        } catch (RejectedExecutionException e) {
            // Closing.
        }
    }

    private void search() {
        List<String> missing = wanted.stream().filter(item -> !known.containsKey(item)).sorted()
                .toList();
        if (missing.isEmpty()) {
            return;
        }
        try (AssetFiles assets = AssetFiles.open(files.assets(), gameJar)) {
            for (String item : missing) {
                if (closed) {
                    return;
                }
                searches++;
                known.put(item, find(assets, item));
            }
        }
        publish();
        save();
    }

    private void publish() {
        Map<String, String> found = new HashMap<>();
        known.forEach((item, code) -> {
            if (!code.isEmpty()) {
                found.put(item, code);
            }
        });
        codes = Map.copyOf(found);
    }

    /** The name of the picture of the item, or "" if there is none that can be used. */
    private String find(AssetFiles assets, String item) {
        try {
            Matcher id = ITEM.matcher(item);
            if (!id.matches()) {
                return "";
            }
            BufferedImage picture = picture(assets, id.group(1), "item/" + id.group(2));
            if (picture == null) {
                return "";
            }
            byte[] png = encode(picture);
            if (png.length > MAX_PICTURE) {
                return "";
            }
            String code = code(png);
            if (pictures.putIfAbsent(code, png) == null) {
                save(code, png);
            }
            return code;
        } catch (IOException | RuntimeException | StackOverflowError e) {
            LOG.debug("No picture for {}", item, e);
            return "";
        }
    }

    private BufferedImage picture(AssetFiles assets, String namespace, String model)
            throws IOException {
        Map<String, String> textures = new LinkedHashMap<>();
        String next = namespace + ":" + model;
        Set<String> seen = new HashSet<>();
        boolean flat = false;
        while (next != null && seen.size() < MAX_DEPTH && seen.add(next)) {
            String[] parts = split(next);
            // Built into the game: a flat picture of the layers.
            if (FLAT.contains(parts[1].substring(parts[1].lastIndexOf('/') + 1))) {
                flat = true;
            }
            byte[] content = assets.read(parts[0], "models/" + parts[1] + ".json", MAX_MODEL);
            if (content == null) {
                break;
            }
            String json = new String(content, StandardCharsets.UTF_8);
            if (RichText.tooDeep(json)) {
                return null;
            }
            JsonObject object = JsonParser.parseString(
                    json.startsWith("\uFEFF") ? json.substring(1) : json).getAsJsonObject();
            JsonElement own = object.get("textures");
            if (own != null && own.isJsonObject()) {
                own.getAsJsonObject().entrySet().forEach(entry -> {
                    if (entry.getValue().isJsonPrimitive()) {
                        textures.putIfAbsent(entry.getKey(), entry.getValue().getAsString());
                    }
                });
            }
            JsonElement parent = object.get("parent");
            next = parent != null && parent.isJsonPrimitive() ? parent.getAsString() : null;
        }
        if (flat || textures.containsKey("layer0")) {
            BufferedImage result = null;
            for (int layer = 0; layer < LAYERS; layer++) {
                BufferedImage image = texture(assets, textures, "layer" + layer);
                if (image == null) {
                    break;
                }
                result = result == null ? image : over(image, result);
            }
            if (result != null) {
                return result;
            }
        }
        List<String> sides = new ArrayList<>(SIDES);
        textures.keySet().stream().filter(key -> !SIDES.contains(key)).forEach(sides::add);
        for (String side : sides.subList(0, Math.min(sides.size(), MAX_DEPTH))) {
            BufferedImage image = texture(assets, textures, side);
            // A side with holes is mostly an unfolded or nearly empty texture, which says nothing.
            if (image != null && isOpaque(image)) {
                return image;
            }
        }
        return null;
    }

    private static String[] split(String id) {
        int colon = id.indexOf(':');
        return colon < 0 ? new String[] {"minecraft", id}
                : new String[] {id.substring(0, colon), id.substring(colon + 1)};
    }

    /** The first frame of the texture a model names, at most 64 pixels wide, or null. */
    private static BufferedImage texture(
            AssetFiles assets, Map<String, String> textures, String key) throws IOException {
        String value = textures.get(key);
        for (int i = 0; value != null && value.startsWith("#") && i < MAX_DEPTH; i++) {
            value = textures.get(value.substring(1));
        }
        if (value == null || value.startsWith("#")) {
            return null;
        }
        String[] parts = split(value);
        byte[] content = assets.read(parts[0], "textures/" + parts[1] + ".png", MAX_TEXTURE);
        return content == null ? null : decode(content);
    }

    private static BufferedImage decode(byte[] content) throws IOException {
        Iterator<ImageReader> readers = ImageIO.getImageReadersByFormatName("png");
        if (!readers.hasNext()) {
            return null;
        }
        ImageReader reader = readers.next();
        try (ImageInputStream in =
                new MemoryCacheImageInputStream(new ByteArrayInputStream(content))) {
            reader.setInput(in, true, true);
            // Read from the header, before anything as large as the picture claims to be exists.
            int width = reader.getWidth(0);
            int height = reader.getHeight(0);
            // Anything taller is an animation, with its frames below each other.
            if (width < 1 || width > MAX_WIDTH || height > MAX_HEIGHT || height % width != 0) {
                return null;
            }
            ImageReadParam first = reader.getDefaultReadParam();
            first.setSourceRegion(new java.awt.Rectangle(width, width));
            return shrink(reader.read(0, first));
        } finally {
            reader.dispose();
        }
    }

    /** As ARGB of at most 64 pixels, each the average of those it replaces. */
    private static BufferedImage shrink(BufferedImage image) {
        int width = image.getWidth();
        int size = Math.min(width, SIZE);
        // getRGB would brighten grey textures, as Java takes their values for linear light.
        boolean grey = image.getColorModel().getColorSpace().getType() == ColorSpace.TYPE_GRAY;
        int bands = image.getRaster().getNumBands();
        BufferedImage result = new BufferedImage(size, size, BufferedImage.TYPE_INT_ARGB);
        for (int y = 0; y < size; y++) {
            for (int x = 0; x < size; x++) {
                long alpha = 0;
                long red = 0;
                long green = 0;
                long blue = 0;
                int count = 0;
                for (int sy = y * width / size; sy < (y + 1) * width / size; sy++) {
                    for (int sx = x * width / size; sx < (x + 1) * width / size; sx++) {
                        int argb;
                        if (grey && image.getColorModel().getPixelSize() >= 8) {
                            int shift = image.getColorModel().getComponentSize(0) - 8;
                            int value = image.getRaster().getSample(sx, sy, 0) >> shift;
                            int solid = bands > 1
                                    ? image.getRaster().getSample(sx, sy, 1) >> shift : 255;
                            argb = solid << 24 | value << 16 | value << 8 | value;
                        } else {
                            argb = image.getRGB(sx, sy);
                        }
                        int a = argb >>> 24;
                        alpha += a;
                        red += (long) (argb >> 16 & 0xFF) * a;
                        green += (long) (argb >> 8 & 0xFF) * a;
                        blue += (long) (argb & 0xFF) * a;
                        count++;
                    }
                }
                if (alpha > 0) {
                    result.setRGB(x, y, (int) (alpha / count) << 24 | (int) (red / alpha) << 16
                            | (int) (green / alpha) << 8 | (int) (blue / alpha));
                }
            }
        }
        return result;
    }

    private static BufferedImage over(BufferedImage top, BufferedImage bottom) {
        int size = bottom.getWidth();
        for (int y = 0; y < size; y++) {
            for (int x = 0; x < size; x++) {
                int upper = top.getRGB(x * top.getWidth() / size, y * top.getHeight() / size);
                int lower = bottom.getRGB(x, y);
                int a = upper >>> 24;
                int rest = (lower >>> 24) * (255 - a) / 255;
                int alpha = a + rest;
                if (alpha == 0) {
                    continue;
                }
                int mixed = alpha << 24;
                for (int shift = 0; shift <= 16; shift += 8) {
                    mixed |= ((upper >> shift & 0xFF) * a + (lower >> shift & 0xFF) * rest) / alpha
                            << shift;
                }
                bottom.setRGB(x, y, mixed);
            }
        }
        return bottom;
    }

    private static boolean isOpaque(BufferedImage image) {
        for (int y = 0; y < image.getHeight(); y++) {
            for (int x = 0; x < image.getWidth(); x++) {
                if (image.getRGB(x, y) >>> 24 != 255) {
                    return false;
                }
            }
        }
        return true;
    }

    private static byte[] encode(BufferedImage image) throws IOException {
        ImageWriter writer = ImageIO.getImageWritersByFormatName("png").next();
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        // Not ImageIO.write, which may keep a cache file on the disk.
        try (MemoryCacheImageOutputStream out = new MemoryCacheImageOutputStream(bytes)) {
            writer.setOutput(out);
            writer.write(image);
        } finally {
            writer.dispose();
        }
        return bytes.toByteArray();
    }

    private static MessageDigest sha256() {
        try {
            return MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e); // every Java has SHA-256
        }
    }

    private static String code(byte[] content) {
        return HexFormat.of().formatHex(sha256().digest(content), 0, 16);
    }

    /** Changes when the mods do, without reading their content. */
    private String fingerprint() {
        MessageDigest digest = sha256();
        add(digest, files.gameVersion() + " " + gameHash);
        for (Path root : files.assets()) {
            add(digest, stamp(root));
        }
        return HexFormat.of().formatHex(digest.digest());
    }

    private static void add(MessageDigest digest, String text) {
        digest.update((text + "\n").getBytes(StandardCharsets.UTF_8));
    }

    private static String stamp(Path root) {
        try {
            if (root.getFileSystem() != FileSystems.getDefault()) {
                return inJar(root.toUri().toString(), Files.getLastModifiedTime(root).toString());
            }
            Map<String, String> entries = new TreeMap<>();
            try (Stream<Path> walk = Files.walk(root)) {
                walk.filter(Files::isRegularFile).limit(100_000).forEach(file -> {
                    try {
                        entries.put(root.relativize(file).toString(),
                                Files.size(file) + " " + Files.getLastModifiedTime(file));
                    } catch (IOException e) {
                        entries.put(root.relativize(file).toString(), "?");
                    }
                });
            }
            return root + entries.toString();
        } catch (IOException | RuntimeException e) {
            return root.toString();
        }
    }

    /** For a folder in a jar, or whatever the loader makes of one: its name, size and time. */
    static String inJar(String address, String folderTime) {
        String uri = NUMBER.matcher(address).replaceAll("!");
        String jar = jarStamp(uri);
        // Not the time of the folder too: it can be the moment the jar was opened.
        return uri + (jar.isEmpty() ? folderTime : jar);
    }

    /** Of the outermost jar, as those inside it can all have the same made up time. */
    private static String jarStamp(String uri) {
        int from = uri.indexOf("file:");
        int to = uri.indexOf('!');
        if (from < 0) {
            // Such as "union:/path/mod.jar!/assets".
            from = uri.indexOf(':') + 1;
        }
        if (to < from) {
            return "";
        }
        try {
            String file = uri.substring(from, to);
            Path jar = Path.of(URI.create(file.startsWith("file:") ? file : "file:" + file));
            return " " + Files.size(jar) + " " + Files.getLastModifiedTime(jar);
        } catch (IOException | RuntimeException e) {
            return "";
        }
    }

    /** Takes the saved results if they were found in the same mods. */
    private void load() {
        try {
            byte[] content = Files.readAllBytes(dir.resolve("index.json"));
            JsonObject index = JsonParser.parseString(new String(content, StandardCharsets.UTF_8))
                    .getAsJsonObject();
            if (!index.get("source").getAsString().equals(source)) {
                return;
            }
            for (Map.Entry<String, JsonElement> entry
                    : index.getAsJsonObject("items").entrySet()) {
                String code = entry.getValue().getAsString();
                if (code.isEmpty() || read(code)) {
                    known.put(entry.getKey(), code);
                }
            }
            publish();
        } catch (NoSuchFileException e) {
            // The first start.
        } catch (IOException | RuntimeException | StackOverflowError e) {
            LOG.warn("Cannot read the pictures of items, looking for them again: {}", e.toString());
            known.clear();
        }
    }

    private boolean read(String code) {
        if (!CODE.matcher(code).matches()) {
            return false;
        }
        byte[] png = AssetFiles.content(dir.resolve(code + ".png"), MAX_PICTURE);
        if (png == null || !code(png).equals(code)) {
            return false;
        }
        pictures.put(code, png);
        return true;
    }

    private void save() {
        JsonObject items = new JsonObject();
        known.forEach(items::addProperty);
        JsonObject index = new JsonObject();
        index.addProperty("source", source);
        index.add("items", items);
        try {
            write(dir.resolve("index.json"), index.toString().getBytes(StandardCharsets.UTF_8));
        } catch (IOException e) {
            LOG.warn("Cannot save the pictures of items: {}", e.toString());
        }
    }

    /**
     * A picture that cannot be saved is still a picture: it is used from memory, and the next start
     * looks for it again as its file is missing.
     */
    private void save(String code, byte[] png) {
        try {
            write(dir.resolve(code + ".png"), png);
        } catch (IOException e) {
            if (!saveFailed) {
                LOG.warn("Cannot save a picture of an item: {}", e.toString());
                saveFailed = true;
            }
        }
    }

    private static void write(Path file, byte[] content) throws IOException {
        Files.createDirectories(file.getParent());
        Path temporary = file.resolveSibling(file.getFileName() + ".tmp");
        Files.write(temporary, content);
        Files.move(temporary, file,
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
    }

    /**
     * Gives up what is left, so that the server can stop. Never interrupts: that closes a jar of a
     * mod for good while it is being read.
     */
    @Override
    public void close() {
        closed = true;
        worker.shutdown();
        try {
            // A daemon, and files are moved into place whole, so it need not be waited out.
            worker.awaitTermination(CLOSE_WAIT.toMillis(), TimeUnit.MILLISECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
