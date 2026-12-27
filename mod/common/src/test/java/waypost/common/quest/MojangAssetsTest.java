package waypost.common.quest;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static waypost.common.quest.FakeAssets.write;

import java.io.IOException;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class MojangAssetsTest {
    /** A server that never answers the connection cannot be disconnected from. */
    @Test
    // Only so that a close that never returns fails instead of hanging.
    @Timeout(value = 120, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
    void closingDoesNotWaitForAConnectionThatHangs() throws Exception {
        CountDownLatch asked = new CountDownLatch(1);
        CountDownLatch release = new CountDownLatch(1);
        CountDownLatch over = new CountDownLatch(1);
        MojangAssets assets = new MojangAssets(dir.resolve("waypost/assets"),
                new GameFiles("1.21.1", dir, List.of()), uri -> {
                    asked.countDown();
                    try {
                        release.await(60, java.util.concurrent.TimeUnit.SECONDS);
                        throw new IOException("released");
                    } catch (InterruptedException e) {
                        throw new IOException(e);
                    } finally {
                        over.countDown();
                    }
                }, Duration.ofHours(1));
        assets.start(languages::add, (jar, hash) -> jars.add(jar));
        assertTrue(asked.await(60, java.util.concurrent.TimeUnit.SECONDS));
        assets.close();
        assertEquals(1, over.getCount(), "closing waited for the connection");
        assertEquals(Duration.ofSeconds(1), MojangAssets.CLOSE_WAIT);
        release.countDown();
    }

    @TempDir
    Path dir;
    private FakeMojang mojang;
    private final List<byte[]> languages = new CopyOnWriteArrayList<>();
    private final List<Path> jars = new CopyOnWriteArrayList<>();
    private final List<URI> asked = new CopyOnWriteArrayList<>();

    @BeforeEach
    void serve() throws IOException {
        byte[] client = new byte[100_000];
        new java.util.Random(1).nextBytes(client);
        mojang = new FakeMojang(client);
    }

    @AfterEach
    void stop() {
        mojang.close();
    }

    private MojangAssets start(Duration retry) {
        MojangAssets assets = new MojangAssets(dir.resolve("waypost/assets"),
                new GameFiles("1.21.1", dir, List.of()), uri -> {
                    asked.add(uri);
                    return mojang.open(uri);
                }, retry);
        assets.start(languages::add, (jar, hash) -> jars.add(jar));
        return assets;
    }

    private void run() throws InterruptedException {
        try (MojangAssets assets = start(Duration.ofHours(1))) {
            assets.settle();
        }
    }

    private List<String> files() throws IOException {
        Path assets = dir.resolve("waypost/assets");
        if (!Files.exists(assets)) {
            return List.of();
        }
        try (Stream<Path> found = Files.list(assets)) {
            return new ArrayList<>(found.map(f -> f.getFileName().toString()).sorted().toList());
        }
    }

    @Test
    void downloadsInOrderAndOnlyFromMojang() throws Exception {
        run();
        assertArrayEquals(mojang.language, languages.get(0));
        assertArrayEquals(mojang.client, Files.readAllBytes(jars.get(0)));
        assertEquals(FakeMojang.MANIFEST, mojang.requests.get(0));
        assertEquals(FakeMojang.CLIENT, mojang.requests.get(4));
        assertEquals(5, mojang.requests.size());
        assertTrue(asked.stream().allMatch(uri -> uri.getScheme().equals("https")));
        assertEquals(List.of("minecraft-1.21.1.json", "minecraft-client-1.21.1.jar",
                "zh_tw-1.21.1.json"), files());
    }

    @Test
    void theNextStartNeedsNoNetwork() throws Exception {
        run();
        mojang.requests.clear();
        run();
        assertEquals(List.of(), mojang.requests);
        assertEquals(2, languages.size());
        assertEquals(jars.get(0), jars.get(1));
    }

    @Test
    void aFileThatWasDamagedIsDownloadedAgain() throws Exception {
        run();
        Files.writeString(jars.get(0), "half");
        mojang.requests.clear();
        run();
        assertTrue(mojang.requests.contains(FakeMojang.CLIENT));
        assertArrayEquals(mojang.client, Files.readAllBytes(jars.get(1)));
    }

    @Test
    void theJarOfBlueMapIsUsedIfItIsTheOfficialOne() throws Exception {
        Path blueMap = dir.resolve("bluemap/minecraft-client-1.21.1.jar");
        write(blueMap, mojang.client);
        run();
        assertEquals(List.of(blueMap), jars);
        assertTrue(!mojang.requests.contains(FakeMojang.CLIENT));
    }

    @Test
    void anotherJarOfBlueMapIsLeftAlone() throws Exception {
        Path blueMap = dir.resolve("bluemap/minecraft-client-1.21.1.jar");
        write(blueMap, "something else");
        run();
        assertEquals(dir.resolve("waypost/assets/minecraft-client-1.21.1.jar"), jars.get(0));
        assertEquals("something else", Files.readString(blueMap));
    }

    @ParameterizedTest
    @ValueSource(strings = {FakeMojang.VERSION, FakeMojang.INDEX, FakeMojang.CLIENT})
    void contentThatDoesNotMatchIsThrownAway(String file) throws Exception {
        byte[] changed = mojang.served.get(file).clone();
        changed[changed.length - 1] ^= 1;
        mojang.served.put(file, changed);
        run();
        assertEquals(List.of(), jars);
        assertTrue(files().stream().noneMatch(f -> f.endsWith(".jar") || f.endsWith(".part")),
                files().toString());
    }

    @Test
    void aLongerFileIsThrownAway() throws Exception {
        mojang.served.put(FakeMojang.CLIENT, java.util.Arrays.copyOf(mojang.client, 100_001));
        run();
        assertEquals(List.of(), jars);
    }

    @ParameterizedTest
    @ValueSource(strings = {"http://piston-data.mojang.com/v1/client.jar",
        "https://example.com/client.jar", "https://piston-data.mojang.com.example.com/a",
        "https://user@piston-data.mojang.com/v1/client.jar",
        "https://piston-data.mojang.com:8443/v1/client.jar", "file:///etc/passwd", "not a url"})
    void otherAddressesAreNotAsked(String url) throws Exception {
        mojang.publish(url);
        run();
        assertEquals(List.of(), jars);
        assertEquals(4, asked.size(), asked.toString());
    }

    @Test
    void redirectsAreNotFollowed() throws Exception {
        mojang.redirects.put(FakeMojang.VERSION, "/elsewhere");
        run();
        assertEquals(List.of(FakeMojang.MANIFEST, FakeMojang.VERSION), mojang.requests);
    }

    @Test
    void aFailureIsTriedAgainLater() throws Exception {
        byte[] manifest = mojang.served.remove(FakeMojang.MANIFEST);
        try (MojangAssets assets = start(Duration.ofMillis(50))) {
            assets.settle();
            assertEquals(List.of(), jars);
            mojang.served.put(FakeMojang.MANIFEST, manifest);
            long end = System.nanoTime() + Duration.ofSeconds(20).toNanos();
            while (jars.isEmpty()) {
                assertTrue(System.nanoTime() < end);
                Thread.sleep(20);
            }
        }
    }

    @Test
    // Only so that a close that never returns fails instead of hanging.
    @Timeout(value = 120, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
    void closingStopsADownloadAndTheNextStartBeginsAgain() throws Exception {
        mojang.hold = new CountDownLatch(1);
        MojangAssets assets = start(Duration.ofHours(1));
        long end = System.nanoTime() + Duration.ofSeconds(20).toNanos();
        while (!mojang.requests.contains(FakeMojang.CLIENT)) {
            assertTrue(System.nanoTime() < end);
            Thread.sleep(20);
        }
        assets.close();
        assertEquals(List.of(), jars);
        mojang.hold.countDown();
        mojang.hold = null;
        run();
        assertArrayEquals(mojang.client, Files.readAllBytes(jars.get(0)));
    }
}
