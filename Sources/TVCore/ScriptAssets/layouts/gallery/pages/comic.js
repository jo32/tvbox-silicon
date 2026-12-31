import { look, colors } from "../shared/look.js";
import { card, side } from "../shared/blocks.js";

// The volume, how it stands, and every chapter.
export default ({ page }) => {
  const c = colors(page), { title } = page;
  const words = VStack({ spacing: 6 },
    Text(title.name, { align: "center" }).font(27, "heavy").color(c.ink),
    title.author && Text(title.author, { align: "center", lines: 2 }).font(16).color(c.soft),
    title.place && Text(title.place, { align: "center", lines: 1 }).font(14, "semibold").color(look.accent),
  ).padding({ horizontal: look.side }).width("fill");
  return VStack({ spacing: look.gap },
    page.scene ? SceneSpace().height(page.wide ? 470 : 380)
      : Book({ size: 190 }).padding({ top: 16 }),
    words,
    side(Actions().maxWidth(520)),
    side(Facts()),
    title.overview && side(card(page, Overview())),
    side(Tags()),
    side(Bookmarks()),
    side(Chapters()),
    Related(),
  ).padding({ bottom: 40 });
};
