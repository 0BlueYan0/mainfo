package mainfo.common.playtime;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.util.List;
import java.util.Set;
import java.util.UUID;
import java.util.function.IntFunction;
import org.junit.jupiter.api.Test;

/** Whether somebody is at the controls, judged from one reading to the next. */
class WatcherTest {
    private static final UUID ALEX = UUID.randomUUID();
    private static final UUID SAM = UUID.randomUUID();

    private final Watcher watcher = new Watcher();

    private static Readings alex() {
        return Readings.of(ALEX, "Alex");
    }

    private boolean active(Readings now) {
        return watcher.see(List.of(now.get())).contains(ALEX);
    }

    private boolean after(Readings before, Readings now) {
        watcher.see(List.of(before.get()));
        return active(now);
    }

    @Test
    void turningTheViewCounts() {
        assertEquals(true, after(alex(), alex().yaw(1)));
        assertEquals(true, active(alex().yaw(1).pitch(1)));
        assertEquals(false, active(alex().yaw(1).pitch(1)));
    }

    @Test
    void clickingInAnOpenScreenCounts() {
        assertEquals(true, after(alex().menu(true), alex().menu(true).lastAction(200)));
    }

    @Test
    void anotherSlotCounts() {
        assertEquals(true, after(alex(), alex().slot(1)));
    }

    @Test
    void talkingCounts() {
        watcher.see(List.of(alex().get()));
        watcher.acted(ALEX);
        assertEquals(true, active(alex()));
        assertEquals(false, active(alex()));
    }

    @Test
    void aLaterActionWithoutAnOpenScreenDoesNotCount() {
        assertEquals(false, after(alex(), alex().lastAction(200)));
    }

    @Test
    void inAVehicleOnlyUpAndDownCounts() {
        assertEquals(false, after(alex().riding(true), alex().riding(true).yaw(30)));
        assertEquals(true, active(alex().riding(true).yaw(30).pitch(5)));
    }

    @Test
    void gettingIntoAndOutOfAVehicleIgnoresTheSideways() {
        assertEquals(false, after(alex(), alex().riding(true).yaw(90)));
        assertEquals(false, active(alex().yaw(-40)));
    }

    @Test
    void theViewOfAWatchedPlayerDoesNotCount() {
        assertEquals(false, after(alex().watching(true), alex().watching(true).yaw(30).pitch(9)));
        assertEquals(false, after(alex(), alex().watching(true).yaw(80).pitch(20)));
        // Leaving turns the view back to one's own.
        assertEquals(false, after(alex().watching(true).yaw(80).pitch(20), alex()));
    }

    @Test
    void theFirstReadingAfterRespawningOrChangingWorldOnlyStarts() {
        Readings moved = alex().yaw(50).slot(3).menu(true).lastAction(900);
        assertEquals(false, after(alex(), moved.body(2)));
        assertEquals(false, after(alex(), moved.body(1).world("minecraft:the_nether")));
        assertEquals(true, active(moved.yaw(60)));
    }

    @Test
    void talkingCountsEvenWhenTheWorldChanged() {
        watcher.see(List.of(alex().get()));
        watcher.acted(ALEX);
        assertEquals(true, active(alex().world("minecraft:the_end")));
    }

    @Test
    void nothingCountsAtTheFirstReading() {
        watcher.acted(ALEX);
        assertEquals(false, active(alex().yaw(5).slot(2).menu(true)));
        assertEquals(false, active(alex().yaw(5).slot(2).menu(true)));
    }

    @Test
    void whatSomebodySaidWhileAwayIsForgotten() {
        watcher.see(List.of(alex().get()));
        watcher.see(List.of());
        watcher.acted(ALEX);
        assertEquals(false, active(alex()));
        assertEquals(false, active(alex()));
    }

    @Test
    void everyPlayerIsComparedWithThemselves() {
        Readings sam = Readings.of(SAM, "Sam").yaw(10);
        watcher.see(List.of(alex().get(), sam.get()));
        assertEquals(Set.of(SAM), watcher.see(List.of(alex().get(), sam.yaw(20).get())));
    }

    /** How often the six players of the trial on a real server did something, in 71 seconds. */
    private int activeSeconds(IntFunction<Readings> at) {
        Watcher fresh = new Watcher();
        int active = 0;
        for (int second = 0; second <= 71; second++) {
            active += fresh.see(List.of(at.apply(second).get())).size();
        }
        return active;
    }

    @Test
    void theSixPlayersOfTheTrialAreToldApart() {
        // Still, and Pushed, whose position is not even read.
        assertEquals(0, activeSeconds(second -> alex()));
        // Clicker swings an arm every second.
        assertEquals(0, activeSeconds(second -> alex().lastAction(second)));
        // Looker turns every three seconds.
        assertEquals(23, activeSeconds(second -> alex().yaw(second / 3 * 10)));
        // Crafter clicks in a chest every four seconds.
        assertEquals(17, activeSeconds(second -> alex().menu(true).lastAction(second / 4)));
        // Player walks and looks around.
        assertEquals(71, activeSeconds(second -> alex().yaw(second).lastAction(second)));
    }
}
