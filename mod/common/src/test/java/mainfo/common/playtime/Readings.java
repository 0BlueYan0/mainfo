package mainfo.common.playtime;

import java.util.UUID;
import mainfo.common.PlayerRef;

/** A player who stands still, changed one thing at a time. */
final class Readings {
    private UUID uuid;
    private String name;
    private int body = 1;
    private String world = "minecraft:overworld";
    private float yaw;
    private float pitch;
    private long lastAction = 100;
    private boolean menu;
    private int slot;
    private boolean riding;
    private boolean watching;
    private int playTicks;

    static Readings of(UUID uuid, String name) {
        Readings readings = new Readings();
        readings.uuid = uuid;
        readings.name = name;
        return readings;
    }

    Readings name(String value) {
        name = value;
        return this;
    }

    Readings body(int value) {
        body = value;
        return this;
    }

    Readings world(String value) {
        world = value;
        return this;
    }

    Readings yaw(float value) {
        yaw = value;
        return this;
    }

    Readings pitch(float value) {
        pitch = value;
        return this;
    }

    Readings lastAction(long value) {
        lastAction = value;
        return this;
    }

    Readings menu(boolean value) {
        menu = value;
        return this;
    }

    Readings slot(int value) {
        slot = value;
        return this;
    }

    Readings riding(boolean value) {
        riding = value;
        return this;
    }

    Readings watching(boolean value) {
        watching = value;
        return this;
    }

    Readings playTicks(int value) {
        playTicks = value;
        return this;
    }

    Reading get() {
        return new Reading(new PlayerRef(uuid, name), body, world, yaw, pitch, lastAction, menu,
                slot, riding, watching, playTicks);
    }
}
