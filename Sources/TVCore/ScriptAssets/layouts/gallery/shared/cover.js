import * as THREE from "three";

// A cover as a thin card, grey until its picture is there. `card.userData.show()` asks for the picture: call it when the
// card comes near the screen, so that a long list doesn't load every cover at once.
export function cover(page, address, width, height) {
  const face = new THREE.MeshBasicMaterial({ color: "#23252d" });
  const card = new THREE.Mesh(new THREE.PlaneGeometry(width, height), face);
  let asked = !address;
  card.userData.show = () => {
    if (asked) return;
    asked = true;
    page.image(address).then((picture) => {
      // Fills the card, as a cover does in the app.
      const wide = picture.image.width / picture.image.height, own = width / height;
      if (wide > own) { picture.repeat.x = own / wide; picture.offset.x = (1 - own / wide) / 2; }
      else { picture.repeat.y = wide / own; picture.offset.y = (1 - wide / own) / 2; }
      face.map = picture;
      face.color.set("#ffffff");
      face.needsUpdate = true;
      page.wake();
    }, () => {});
  };
  return card;
}
