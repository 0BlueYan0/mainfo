package waypost.neoforge;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.atomic.AtomicLong;
import org.junit.jupiter.api.Test;

class TickWorkTest {
    private final AtomicLong now = new AtomicLong();
    private final List<Long> busy = new ArrayList<>();
    private final TickWork work = new TickWork(2_000, 3, now::get, busy::add);

    /** Takes {@code cost} of the clock for each of {@code steps} steps. */
    private final class Job implements TickWork.Job {
        final int steps;
        final long cost;
        int done;
        Throwable failure;

        Job(int steps, long cost) {
            this.steps = steps;
            this.cost = cost;
        }

        @Override
        public boolean step() {
            now.addAndGet(cost);
            return ++done == steps;
        }

        @Override
        public void fail(Throwable why) {
            failure = why;
        }
    }

    @Test
    void stopsAtTheBudgetAndGoesOnInTheNextTick() {
        Job job = new Job(5, 1_000);
        assertTrue(work.submit(job));
        work.tick();
        assertEquals(2, job.done);
        work.tick();
        work.tick();
        assertEquals(5, job.done);
        assertEquals(List.of(2_000L, 2_000L, 1_000L), busy);
    }

    @Test
    void allJobsShareTheBudgetOfATick() {
        Job first = new Job(1, 800);
        Job second = new Job(3, 800);
        work.submit(first);
        work.submit(second);
        work.tick();
        assertEquals(1, first.done);
        assertEquals(1, second.done);
    }

    @Test
    void doesNotStartAStepThatWouldLikelyGoPastTheBudget() {
        Job job = new Job(4, 1_500);
        work.submit(job);
        work.tick();
        assertEquals(1, job.done, "a second step would end at 3000 of 2000");
    }

    @Test
    void anIdleTickIsNotCounted() {
        work.tick();
        assertTrue(busy.isEmpty());
    }

    @Test
    void theQueueHasALimit() {
        for (int i = 0; i < 3; i++) {
            assertTrue(work.submit(new Job(1, 1)));
        }
        assertFalse(work.submit(new Job(1, 1)));
    }

    @Test
    void aJobThatThrowsFailsAndTheNextOneRuns() {
        List<Throwable> failures = new ArrayList<>();
        work.submit(new TickWork.Job() {
            @Override
            public boolean step() {
                throw new NoClassDefFoundError("another version");
            }

            @Override
            public void fail(Throwable why) {
                failures.add(why);
            }
        });
        Job next = new Job(1, 1);
        work.submit(next);
        work.tick();
        assertEquals(1, failures.size());
        assertEquals(1, next.done);
    }

    @Test
    void closingFailsWhatWaitsAndRefusesMore() {
        Job waiting = new Job(10, 1_000);
        work.submit(waiting);
        work.tick();
        work.close();
        assertTrue(waiting.failure instanceof QuestEvents.NotNow);
        assertFalse(work.submit(new Job(1, 1)));
    }
}
