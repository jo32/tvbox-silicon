// An artist. `Artwork({ size: 150 })`, `Heading()` and `Actions()` are the pieces of "header".
export default () => VStack({ spacing: 2, align: "leading" },
  Section("header"), Section("waiting"), Section("songs"), Section("albums"), Section("about"),
);
