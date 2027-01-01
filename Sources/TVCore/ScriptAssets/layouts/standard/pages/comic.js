// A comic. On an iPad "top" has everything over the chapters; on an iPhone it comes in four pieces.
export default ({ page }) => VStack({ spacing: page.wide ? 40 : 26, align: "leading" },
  page.wide ? Section("top") : VStack({ spacing: 0, align: "leading" },
    Section("book"), Section("heading"), Section("actions"), Section("about")),
  Section("chapters"), Section("related"),
);
