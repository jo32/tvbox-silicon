// A title's page. The picture is behind it. One there is nothing for takes no room.
export default ({ page }) => VStack({ spacing: 30, align: "leading" },
  // An iPad on its side has the title and the buttons in one block at the foot of the picture.
  page.wide ? Section("top") : VStack({ spacing: 16 },
    Section("art"), Section("title"), Section("facts"), Section("actions"), Section("overview"), Section("ratings"), Section("audience"), Section("loading"),
  ).padding({ horizontal: 20 }),
  Section("failure"),
  Section("episodes"),
  VStack({ spacing: 30, align: "leading", lazy: true },
    Section("cast"), Section("crew"), Section("studios"), Section("genres"), Section("stills"), Section("trailer"), Section("notes"),
    Section("about"), Section("related"), Section("link")),
);
