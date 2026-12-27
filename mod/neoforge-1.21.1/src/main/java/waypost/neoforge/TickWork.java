package waypost.neoforge;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.List;
import java.util.function.LongConsumer;
import java.util.function.LongSupplier;

/**
 * Work that has to happen on the server thread, cut into small steps so that a tick never spends
 * more than the budget on it. Jobs run one after another. {@link #submit} may be called from any
 * thread, the rest only from the server thread.
 */
final class TickWork {
    interface Job {
        /** Does one small part and says whether that was the last one. */
        boolean step() throws Exception;

        /** Called instead of any further step. Also for jobs that never started. */
        void fail(Throwable why);
    }

    private final long budget;
    private final int capacity;
    private final LongSupplier clock;
    private final LongConsumer busyTick;
    private final Deque<Job> jobs = new ArrayDeque<>();
    private boolean closed;

    /** @param busyTick told how long each tick with work took, in the unit of the clock */
    TickWork(long budget, int capacity, LongSupplier clock, LongConsumer busyTick) {
        this.budget = budget;
        this.capacity = capacity;
        this.clock = clock;
        this.busyTick = busyTick;
    }

    synchronized boolean submit(Job job) {
        if (closed || jobs.size() >= capacity) {
            return false;
        }
        jobs.add(job);
        return true;
    }

    void tick() {
        Job job = head();
        if (job == null) {
            return;
        }
        long start = clock.getAsLong();
        long spent = 0;
        long longest = 0;
        // A step is only started if one like the longest so far still fits.
        while (job != null && spent < budget && spent + longest <= budget) {
            long before = spent;
            boolean done;
            try {
                done = job.step();
            } catch (Throwable e) {
                done = true;
                job.fail(e);
            }
            spent = clock.getAsLong() - start;
            longest = Math.max(longest, spent - before);
            if (done) {
                synchronized (this) {
                    jobs.pollFirst();
                }
                job = head();
            }
        }
        busyTick.accept(spent);
    }

    void close() {
        List<Job> left;
        synchronized (this) {
            closed = true;
            left = new ArrayList<>(jobs);
            jobs.clear();
        }
        IllegalStateException stopped = new QuestEvents.NotNow("The server is stopping");
        left.forEach(job -> job.fail(stopped));
    }

    private synchronized Job head() {
        return jobs.peekFirst();
    }
}
