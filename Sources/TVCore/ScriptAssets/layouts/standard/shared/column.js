// Sections under each other. The first `page.eager` are laid out at once, the others when they come near the screen.
export const column = (page, spacing, draw = Section) => {
  const first = page.sections.slice(0, page.eager), rest = page.sections.slice(page.eager);
  return VStack({ spacing, align: "leading" },
    first.map(name => draw(name)),
    rest.length > 0 && VStack({ spacing, align: "leading", lazy: true }, rest.map(name => draw(name))));
};
