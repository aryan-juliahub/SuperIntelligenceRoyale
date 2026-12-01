// Generates one real suroi "normal" map with the server's own GameMap and writes
// the client-side view of it (terrain polygons + map packet objects) to JSON.
// Math.random is replaced by a seeded PRNG so the output is reproducible.
// Run: ~/.bun/bin/bun tools/dump-map.ts [seed] [out.json]
import { writeFileSync } from "node:fs";

const seed = Number(process.argv[2] ?? 1337);
const out = process.argv[3] ?? new URL("../maps/map_" + seed + ".json", import.meta.url).pathname;

let s = seed >>> 0;
Math.random = () => {
    s = (s + 0x6D2B79F5) >>> 0;
    let t = s;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
};

const { Game } = await import("../../suroi/server/src/game");
const { PacketStream } = await import("../../suroi/common/src/packets/packetStream");
const { ObjectCategory, TeamMode } = await import("../../suroi/common/src/constants");

const game = new Game(0, TeamMode.Solo, "normal");
const map = game.map;
const terrain = map.terrain;

const packet = new PacketStream(map.buffer).deserialize() as any;

const pts = (p: readonly { x: number, y: number }[]) => p.map(v => [v.x, v.y]);

const { Angle, halfπ } = await import("../../suroi/common/src/utils/math");
const { RotationMode } = await import("../../suroi/common/src/constants");

// Rotation as the client decodes it from obstacle full data (objectsSerializations.ts).
const clientRotation = (o: any): number => {
    switch (o.definition.rotationMode) {
        case RotationMode.Full: return o.rotation;
        case RotationMode.Limited: return -Angle.normalize(o.rotation) * halfπ;
        case RotationMode.Binary: return o.rotation * halfπ;
        default: return 0;
    }
};

const objects: any[] = [];
for (const b of game.grid.pool.getCategory(ObjectCategory.Building)) {
    objects.push({ kind: "building", id: b.id, idString: b.definition.idString, x: b.position.x, y: b.position.y,
        rotation: Angle.orientationToRotation(b.orientation), orientation: b.orientation, layer: b.layer });
}
for (const o of game.grid.pool.getCategory(ObjectCategory.Obstacle)) {
    objects.push({ kind: "obstacle", id: o.id, idString: o.definition.idString, x: o.position.x, y: o.position.y,
        rotation: o.definition.isDoor ? Angle.orientationToRotation(o.rotation) : clientRotation(o),
        scale: o.scale, layer: o.layer, onMap: !o.definition.hideOnMap });
}

const data = {
    seed, mapSeed: packet.seed,
    width: packet.width, height: packet.height,
    oceanSize: packet.oceanSize, beachSize: packet.beachSize,
    beach: pts(terrain.beachHitbox.points),
    grass: pts(terrain.grassHitbox.points),
    rivers: terrain.rivers.map(r => ({
        isTrail: r.isTrail,
        bank: pts(r.bankHitbox.points),
        water: r.waterHitbox ? pts(r.waterHitbox.points) : null
    })),
    places: packet.places,
    objects
};

writeFileSync(out, JSON.stringify(data));
console.log(`wrote ${out}: ${objects.length} objects (${objects.filter((o: any) => o.kind === "building").length} buildings), ${data.rivers.length} rivers`);
process.exit(0);
