import * as THREE from "three";
import { look } from "../shared/look.js";
import { cover } from "../shared/cover.js";

// Explore as a curved wall: swipe sideways through the titles of a list, up and down through the lists.
export default (page) => {
  page.scene.background = new THREE.Color(look.background);
  const width = Math.min(340, page.width * 0.72, (page.height - page.safe.top - page.safe.bottom) * 0.46), height = width * 1.5, step = width + look.gap, row = page.height;
  // The middle of the cards: under a list's title, over the names and the tab bar.
  const middle = page.safe.top + 60 + height / 2 + Math.max(0, page.height - page.safe.top - page.safe.bottom - height - 130) / 2;
  let lists = [];

  function build(data) {
    for (const list of lists) page.remove(list.group);
    lists = (data.lists ?? []).map((list, index) => {
      const group = new THREE.Group();
      group.position.y = -index * row;
      const title = page.text(list.title, { ...look.title, width: page.width - 40 });
      title.position.set(page.width / 2, -middle + height / 2 + 34, 0);
      group.add(title);
      const cards = list.items.map((item) => {
        const card = new THREE.Group();
        const picture = cover(page, item.poster, width, height);
        card.userData.show = picture.userData.show;
        card.add(picture);
        const name = page.text(item.name, { size: 17, width, align: "center" });
        name.position.y = -height / 2 - 22;
        const facts = page.text([item.year, item.rating && `★ ${item.rating.toFixed(1)}`].filter(Boolean).join(" · ") || " ", { ...look.small, width, align: "center" });
        facts.position.y = -height / 2 - 44;
        card.userData.words = new THREE.Group();
        card.userData.words.add(name, facts);
        card.add(card.userData.words);
        page.onTap(card, () => page.open(item), { label: item.name });
        group.add(card);
        return card;
      });
      page.scene.add(group);
      return { group, cards, id: list.id, at: page.saved[list.id] ?? 0 };
    });
    page.scroll.step = row;
    page.scroll.max = Math.max(0, lists.length - 1) * row;
    page.slide.step = step;
    current = -1;
  }

  let current = -1;
  const start = page.camera.position.y;
  build(page.data);

  return {
    data: build,
    update() {
      page.camera.position.y = start - page.scroll.at;
      const nearest = Math.max(0, Math.min(lists.length - 1, Math.round(page.scroll.at / row)));
      if (nearest !== current && lists[nearest]) {
        // Each list keeps its own place.
        current = nearest;
        page.slide.max = Math.max(0, lists[nearest].cards.length - 1) * step;
        page.slide.to(lists[nearest].at, true);
      }
      lists.forEach((list, index) => {
        list.group.visible = Math.abs(index * row - page.scroll.at) < row * 1.2;
        if (!list.group.visible) return;
        if (index === current) page.saved[list.id] = list.at = page.slide.at;
        list.cards.forEach((card, place) => {
          const away = (place * step - list.at) / step;
          card.visible = Math.abs(away) < 3;
          if (!card.visible) return;
          card.userData.show();
          card.position.set(page.width / 2 + away * step * 0.86, -middle, -Math.abs(away) * 90);
          // Only the one in front says its name.
          card.userData.words.visible = Math.abs(away) < 0.5;
          card.rotation.y = page.still ? 0 : -away * 0.42;
        });
      });
    },
  };
};
