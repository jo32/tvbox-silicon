// A source's video, under its player. "episodes" also says when the video can't be loaded, so keep it.
export default () => VStack({ spacing: 20, align: "leading" },
  Section("heading"), Section("extras"), Section("actions"), Section("banner"), Section("tmdb"), Section("overview"), Section("episodes"), Section("related"),
);
