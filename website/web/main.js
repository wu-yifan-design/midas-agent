import { createDemo } from "./demo.js";
import { createHero } from "./hero.js";

let demoStarted = false;
const startDemo = () => {
  if (demoStarted) return;
  demoStarted = true;
  createDemo();
};

const hero = await createHero({ onGold: startDemo });

// Links that lead below the stage gild it first: those sections are not laid out until then.
for (const link of document.querySelectorAll("[data-wake]")) {
  link.addEventListener("click", () => hero.wake());
}
if (["#how", "#download"].includes(location.hash)) {
  hero.wake();
  document.querySelector(location.hash)?.scrollIntoView();
}
