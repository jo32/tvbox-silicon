import { look, colors } from "../shared/look.js";
import { card, pills, side } from "../shared/blocks.js";

// The book, what it is, and where you stopped; the chapters themselves only where there is room for them.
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
    pills(page, [title.status, ...(title.tags ?? [])]),
    side(Actions().maxWidth(520)),
    title.overview && side(card(page, Overview())),
    side(VStack({ spacing: 12 }, page.wide ? Chapters() : Contents(), Source())),
  ).padding({ bottom: 40 });
};
