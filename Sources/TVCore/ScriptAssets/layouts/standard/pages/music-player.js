// The music player held upright, in Player Style › Standard. `page.panel` is "lyrics" or "queue" when one is open.
// The cover flies to wherever "cover" is, and into "heading" when a panel opens.
export default ({ page }) => VStack({ spacing: 0 },
  page.panel
    ? [Section("heading"), Section("panel")]
    : [Section("space"), Section("cover"), Section("space"), Section("heading"), Section("lyrics")],
  Section("controls"),
);
