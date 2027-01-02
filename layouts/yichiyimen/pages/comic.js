// 漫画页: 标准区块, 章节优先
export default ({ page }) => VStack({ spacing: 16, align: "leading" },
  ["book", "heading", "actions", "about", "chapters", "related"]
    .filter((n) => (page.sections ?? []).includes(n)).map((n) => Section(n)));
