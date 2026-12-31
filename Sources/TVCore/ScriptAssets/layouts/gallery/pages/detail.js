import { look } from "../shared/look.js";

// A title's page: its picture first, then what to play. Each block is the app's own; the order and the rest are ours.
export default ({ page, state }) => {
  const more = state(false);
  return VStack({ spacing: look.gap },
    Heading().padding({ top: 330 }),
    Actions(),
    Episodes(),
    Overview(),
    Stills(),
    Cast(),
    more.value ? [Ratings(), Audience(), Trailer(), Crew(), Studios(), Genres(), Notes(), Facts()]
      : Button(Text("• • •").font(16, "bold").padding({ horizontal: 22, vertical: 10 }).glass(), () => more.toggle(), { label: "More" }),
    Related(),
  ).padding({ bottom: 40 });
};
