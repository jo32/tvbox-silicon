// What the pages share: change a number or a colour here and all of them follow.
export const look = {
  gap: 22,        // between the blocks of a title's page
  side: 20,       // the margin left and right
  space: 30,      // between two rows
  radius: 12,     // corners of a cover
  accent: "#ff5a3c",
  star: "#ffae1a",
};
export const colors = (page) => page.dark
  ? { back: "#0b0c10", card: "#1b1d24", ink: "#ffffff", soft: "#ffffffa8", faint: "#ffffff38", glow: 0.42 }
  : { back: "#f6f5f3", card: "#ffffff", ink: "#15161a", soft: "#5a5c64", faint: "#15161a30", glow: 0.3 };
