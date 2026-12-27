package waypost.common.quest;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/** A task that is still running while its thread is closed. */
final class Busy implements Runnable {
    private final CountDownLatch started = new CountDownLatch(1);
    private final CountDownLatch release = new CountDownLatch(1);
    private final CountDownLatch done = new CountDownLatch(1);
    private volatile boolean interrupted;

    @Override
    public void run() {
        started.countDown();
        try {
            release.await(60, TimeUnit.SECONDS);
        } catch (InterruptedException e) {
            interrupted = true;
        }
        done.countDown();
    }

    void closeAndCheck(Runnable close) throws InterruptedException {
        assertTrue(started.await(60, TimeUnit.SECONDS));
        close.run();
        assertEquals(1, done.getCount(), "closing waited until the work was over");
        release.countDown();
        assertTrue(done.await(60, TimeUnit.SECONDS));
        assertFalse(interrupted);
    }
}
