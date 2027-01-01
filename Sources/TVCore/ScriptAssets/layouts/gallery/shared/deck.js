import { CatmullRomCurve3, Color, CylinderGeometry, DirectionalLight, Group, Mesh, MeshBasicMaterial, MeshStandardMaterial, PointLight, SphereGeometry, TubeGeometry, Vector3 } from "three";
import { RoundedBoxGeometry } from "three/addons/geometries/RoundedBoxGeometry.js";
import { bar } from "./vinyl.js";

// A turntable: the record lies at its middle, 2 wide. The arm is where the song is.
const PIVOT = new Vector3(1.42, 0, -0.78), ARM = 1.46, FAR = Math.hypot(PIVOT.x, PIVOT.z), TOWARD = Math.atan2(-PIVOT.x, -PIVOT.z);
// The angle of the arm that puts its needle so far from the middle.
const swing = (r) => Math.acos((FAR * FAR + ARM * ARM - r * r) / (2 * FAR * ARM));

export function deck(page, scene) {
  const group = new Group(), turning = new Group(), arm = new Group(), lift = new Group();
  const black = new MeshStandardMaterial({ color: 0x0e0e10, roughness: 0.42, metalness: 0.35 }), soft = new MeshStandardMaterial({ color: 0x0b0b0c, roughness: 0.85 }), steel = new MeshStandardMaterial({ color: 0xc9ccd2, roughness: 0.2, metalness: 1 }), dark = new MeshStandardMaterial({ color: 0x2a2b2f, roughness: 0.32, metalness: 0.9 });
  const add = (parent, geometry, material, x = 0, y = 0, z = 0) => { const mesh = new Mesh(geometry, material); mesh.position.set(x, y, z); parent.add(mesh); return mesh; };
  const round = (top, bottom, high) => new CylinderGeometry(top, bottom, high, 96);

  add(group, new RoundedBoxGeometry(3.3, 0.2, 2.5, 4, 0.05), black, 0.3, -0.18, 0.02);
  add(group, new RoundedBoxGeometry(3.24, 0.05, 2.44, 2, 0.02), dark, 0.3, -0.31, 0.02);
  add(group, round(1.1, 1.12, 0.02), soft, 0, -0.07);
  add(turning, round(1.06, 1.06, 0.075), steel, 0, -0.03);
  add(turning, round(1.035, 1.035, 0.02), soft, 0, 0.002);
  add(turning, round(0.02, 0.02, 0.1), steel, 0, 0.06);
  group.add(turning);
  // Speed, pitch and a start button.
  add(group, round(0.1, 0.105, 0.045), dark, -1.12, -0.06, 1.04); add(group, round(0.085, 0.085, 0.05), steel, -1.12, -0.055, 1.04);
  add(group, new RoundedBoxGeometry(0.05, 0.012, 0.62, 2, 0.005), soft, 1.72, -0.078, 0.62); add(group, new RoundedBoxGeometry(0.13, 0.05, 0.07, 2, 0.012), steel, 1.72, -0.06, 0.7);

  // The arm: its base, a pipe bent like an S, a weight behind and the head with the needle.
  add(group, round(0.21, 0.23, 0.05), dark, PIVOT.x, -0.055, PIVOT.z); add(group, round(0.1, 0.12, 0.17), steel, PIVOT.x, 0.03, PIVOT.z);
  arm.position.set(PIVOT.x, 0.15, PIVOT.z);
  const way = new CatmullRomCurve3([[0, 0, -0.3], [0, 0, 0.1], [0, 0, 0.42], [0.1, 0, 0.78], [0.09, 0, 1.06], [0, -0.03, ARM - 0.16]].map((p) => new Vector3(...p)));
  add(lift, new TubeGeometry(way, 60, 0.021, 14), steel);
  const weight = add(lift, round(0.085, 0.085, 0.17), dark, 0, 0, -0.36); weight.rotation.x = Math.PI / 2;
  const ring = add(lift, round(0.088, 0.088, 0.03), steel, 0, 0, -0.29); ring.rotation.x = Math.PI / 2;
  const head = add(lift, new RoundedBoxGeometry(0.1, 0.045, 0.24, 2, 0.012), black, -0.01, -0.045, ARM - 0.05); head.rotation.y = -0.38;
  add(lift, round(0.05, 0.05, 0.05), steel, 0, 0.0, 0);
  arm.add(lift); group.add(arm);
  const rest = add(group, round(0.02, 0.02, 0.2), steel, PIVOT.x + 0.29, 0.03, PIVOT.z + 0.86);
  rest.visible = false;

  // A small lamp at the arm, and the warm bar along the front.
  const bulb = add(group, new SphereGeometry(0.03, 20, 14), new MeshBasicMaterial({ color: 0xffffff }), PIVOT.x, 0.24, PIVOT.z), lamp = new PointLight(0xfff0dc, 0, 5, 1.6), warm = bar(3.05, "#ffa650", { spill: 0.75, table: 4 }), under = new PointLight(0xff9a48, 0, 6, 1.6);
  lamp.position.set(PIVOT.x - 0.1, 0.8, PIVOT.z + 0.1);
  warm.group.position.set(0.3, -0.34, 1.3); under.position.set(0.3, -0.1, 1.9);
  const key = new DirectionalLight(0xffffff, 0), side = new DirectionalLight(0xaebfff, 0);
  key.position.set(-3, 6, 3); side.position.set(3, 3, -5);
  group.add(lamp, warm.group, under, key, side);
  scene.environment = page.room(0.04);
  scene.add(group);
  return {
    group, turning,
    // `light`: how much of it is seen; `on`: the arm from its rest to the record; `at`: where the song is, 0 to 1; `glow`: the bars.
    set({ light, on, at, glow }) {
      group.visible = light > 0.001;
      scene.environmentIntensity = 0.34 * light; key.intensity = 1.1 * light; side.intensity = 0.9 * light;
      const reach = Math.min(1, on / 0.75), down = Math.max(0, (on - 0.75) / 0.25), r = 0.95 + (0.42 - 0.95) * at, angle = swing(1.32) + (swing(r) - swing(1.32)) * reach * reach * (3 - 2 * reach);
      arm.rotation.y = TOWARD + angle;
      lift.rotation.x = -0.09 * (1 - down) + 0.028;
      bulb.material.color.setRGB(3.4, 3, 2.5).multiplyScalar(light * (0.12 + on * 0.88)); lamp.intensity = 0.7 * light * on;
      warm.lit.value = glow; warm.power.value = light; under.intensity = 2.2 * glow * light;
    },
  };
}
