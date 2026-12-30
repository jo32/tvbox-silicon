import * as THREE from "three";
import { look } from "../shared/look.js";
import { cover } from "../shared/cover.js";

// Watch Now as a stack of cards: what was watched last stands in front, the ones before it behind.
export default (page) => {
  page.scene.background = new THREE.Color(look.background);
  const width = Math.min(320, page.width * 0.74), height = width * 1.35, step = 220;
  let cards = [];

  function build(data) {
    for (const card of cards) page.remove(card);
    const watching = data.lists?.find((list) => list.id === "continue")?.items ?? [];
    cards = (watching.length ? watching : data.lists?.flatMap((list) => list.items) ?? []).map((item) => {
      const card = new THREE.Group();
      const picture = cover(page, item.poster, width, height);
      card.userData.show = picture.userData.show;
      card.add(picture);
      const name = page.text(item.name, { ...look.title, size: 22, width });
      name.position.y = -height / 2 - 26;
      const episode = page.text(item.episode || item.source || " ", { ...look.small, width });
      episode.position.y = -height / 2 - 52;
      card.add(name, episode);
      if (item.progress > 0) {
        const bar = (part, color, z) => {
          const line = new THREE.Mesh(new THREE.PlaneGeometry(width * part, 4), new THREE.MeshBasicMaterial({ color }));
          line.position.set((width * (part - 1)) / 2, -height / 2 + 2, z);
          card.add(line);
        };
        bar(1, "#555a66", 1);
        bar(Math.max(0.01, item.progress), "#ff5a5f", 2);
      }
      page.onTap(card, () => page.open(item), { label: [item.name, item.episode].filter(Boolean).join(", ") });
      page.scene.add(card);
      return card;
    });
    page.scroll.step = step;
    page.scroll.max = Math.max(0, cards.length - 1) * step;
  }
  build(page.data);

  return {
    data: build,
    update() {
      cards.forEach((card, place) => {
        const away = place - page.scroll.at / step;
        card.visible = away > -1.2 && away < 5;
        if (!card.visible) return;
        card.userData.show();
        // In front it falls away below; behind, each stands a little higher and further back.
        const back = Math.max(0, away), gone = Math.max(0, -away);
        card.position.set(page.width / 2, -page.height * 0.48 + back * 46 - gone * page.height, -back * 130);
        card.rotation.x = page.still ? 0 : -gone * 0.6;
      });
    },
  };
};
