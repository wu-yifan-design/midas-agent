// The staged window in "How to use": it plays the four steps in a loop, and a click on a
// step jumps to it. Everything shown is made up; nothing here talks to the app.

const REQUESTS = [
  ["Sample Store 1", "Menu update"],
  ["Sample Store 2", "New opening hours"],
  ["Sample Store 3", "Photo change"],
  ["Sample Store 4", "Menu update"],
  ["Sample Store 5", "Holiday hours"],
  ["Sample Store 6", "New item"],
];

export function createDemo() {
  const demo = document.getElementById("demo");
  const desk = demo.querySelector(".demo__desk");
  const win = document.getElementById("win");
  const rows = document.getElementById("rows");
  const notch = document.getElementById("notch");
  const notchText = document.getElementById("notchText");
  const cardYes = document.getElementById("cardYes");
  const cursor = document.getElementById("cursor");
  const say = document.getElementById("say");
  const keys = [...document.querySelectorAll("#keys kbd")];
  const steps = [...document.querySelectorAll("#steps .step")];
  const still = matchMedia("(prefers-reduced-motion: reduce)");

  // Each play gets a number; a pause that wakes up under a newer number ends its sequence.
  let run = 0;
  let current = 0;
  let visible = false;
  const STOP = Symbol("stop");
  const pause = (ms, id) =>
    new Promise((resolve, reject) => {
      setTimeout(() => (id === run ? resolve() : reject(STOP)), still.matches ? 0 : ms);
    });

  // --- Setting the scene -----------------------------------------------------------------

  const flag = (name, on) => demo.classList.toggle(name, on);

  function row([name, what], done) {
    const item = document.createElement("li");
    item.className = "row";
    item.innerHTML = `<span class="row__dot"></span><span class="row__text"><b>${name}</b><span>${what}</span></span><span class="row__btn">Accept</span>`;
    if (done) accept(item);
    return item;
  }

  function accept(item) {
    item.classList.remove("is-hit");
    item.classList.add("is-done");
    item.querySelector(".row__btn").textContent = "Accepted";
  }

  function setKeys(down) {
    keys.forEach((key, index) => key.classList.toggle("is-down", index < down));
  }

  function setNotch(icon, html) {
    flag("has-notch", Boolean(icon));
    if (!icon) return;
    notch.dataset.icon = icon;
    notchText.innerHTML = html;
  }

  // Moves the pointer to a point given as fractions of an element (the desk by default).
  function point(fx, fy, seconds, element = desk) {
    const frame = desk.getBoundingClientRect();
    const box = element.getBoundingClientRect();
    cursor.style.setProperty("--t", `${seconds}s`);
    cursor.style.setProperty("--x", `${box.left - frame.left + box.width * fx}px`);
    cursor.style.setProperty("--y", `${box.top - frame.top + box.height * fy}px`);
  }

  function wave() {
    flag("is-waving", false);
    void win.offsetWidth;
    flag("is-waving", true);
  }

  // The scene as it stands when a step begins, so any step can be jumped to.
  function reset(step) {
    for (const name of ["is-waving", "has-card", "is-auto", "is-acting"]) flag(name, false);
    flag("has-frame", step === 2);
    setKeys(step === 2 ? 3 : 0);
    setNotch(step === 2 ? "listen" : null, "Listening…");
    say.textContent = "";
    rows.replaceChildren(...REQUESTS.slice(0, 4).map((request, index) => row(request, step === 3 && index < 3)));
    if (step === 0) point(0.9, 0.88, 0);
    else point(0.62, 0.56, 0, win);
  }

  async function speak(text, id) {
    for (let length = 1; length <= text.length; length++) {
      say.textContent = text.slice(0, length);
      notchText.textContent = say.textContent;
      await pause(34, id);
    }
  }

  async function click(item, id) {
    item.classList.add("is-hit");
    await pause(200, id);
    accept(item);
  }

  // --- The four steps --------------------------------------------------------------------

  // Wording in the notch and on the card is the app's own (Agent.describe, offerAutopilot).
  const play = [
    // Point at a window: the app takes the one under the cursor.
    async (id) => {
      await pause(600, id);
      point(0.62, 0.56, 1, win);
      await pause(2200, id);
    },

    // Hold the hotkey: the frame goes on that window and the notch drops.
    async (id) => {
      await pause(500, id);
      for (let down = 1; down <= 3; down++) {
        setKeys(down);
        await pause(150, id);
      }
      flag("has-frame", true);
      setNotch("listen", "Listening…");
      await pause(2000, id);
    },

    // Say it, let go, and the command is carried out.
    async (id) => {
      await pause(400, id);
      await speak("accept the first three", id);
      await pause(450, id);
      setKeys(0);
      wave();
      setNotch("work", "“accept the first three”");
      await pause(900, id);
      for (const item of [...rows.children].slice(0, 3)) {
        setNotch("work", "Clicking “Accept”");
        await click(item, id);
        await pause(380, id);
      }
      setNotch("done", "Accepted the first three requests");
      await pause(2000, id);
      if (still.matches) return;
      flag("has-frame", false);
      setNotch(null);
      say.textContent = "";
      await pause(600, id);
    },

    // Ask for something that lasts: Midas offers an auto-pilot and then keeps watch.
    async (id) => {
      await pause(400, id);
      setKeys(3);
      flag("has-frame", true);
      setNotch("listen", "Listening…");
      await pause(500, id);
      await speak("keep accepting these as they come in", id);
      await pause(450, id);
      setKeys(0);
      wave();
      setNotch("work", "Setting up auto-pilot…");
      await pause(900, id);
      // Nothing starts without a yes.
      flag("has-card", true);
      await pause(900, id);
      point(0.5, 0.6, 0.7, cardYes);
      await pause(900, id);
      cardYes.classList.add("is-hit");
      await pause(220, id);
      cardYes.classList.remove("is-hit");
      flag("has-card", false);
      flag("is-auto", true);
      setNotch("auto", "<b>Auto-pilot</b> · Watching");
      await pause(500, id);
      // You go back to your own work; the window is looked after.
      point(0.95, 0.9, 1.6);

      for (let round = 0; round < 3; round++) {
        await pause(1300, id);
        let item = [...rows.children].find((candidate) => !candidate.classList.contains("is-done"));
        if (!item) {
          item = row(REQUESTS[3 + round]);
          item.classList.add("is-new");
          rows.prepend(item);
          void item.offsetWidth;
          item.classList.remove("is-new");
          await pause(900, id);
        }
        flag("is-acting", true);
        setNotch("auto", "<b>Auto-pilot</b> · Clicking “Accept”");
        await pause(550, id);
        await click(item, id);
        await pause(350, id);
        flag("is-acting", false);
        setNotch("auto", "<b>Auto-pilot</b> · Acted, watching again");
      }
      await pause(2200, id);
    },
  ];

  async function start(step) {
    const id = ++run;
    try {
      // Runs on round the four steps until something else starts a play.
      for (;;) {
        current = step;
        steps.forEach((button, index) => button.classList.toggle("is-active", index === step));
        reset(step);
        await play[step](id);
        if (still.matches) return;
        step = (step + 1) % play.length;
      }
    } catch (reason) {
      if (reason !== STOP) throw reason;
    }
  }

  steps.forEach((button, index) => button.addEventListener("click", () => start(index)));

  // Play only while the window is on screen.
  new IntersectionObserver(
    ([entry]) => {
      if (entry.isIntersecting === visible) return;
      visible = entry.isIntersecting;
      if (visible) start(current);
      else run++;
    },
    { threshold: 0.25 },
  ).observe(demo);

  reset(0);
  steps[0].classList.add("is-active");
}
