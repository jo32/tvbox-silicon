// An album or a playlist. `Artwork({ size: 200 })`, `Heading()` and `Actions()` are the pieces of "header".
export default () => VStack({ spacing: 2, align: "leading" },
  Section("header"), Section("waiting"), Section("songs"), Section("about"), Section("related"),
);
