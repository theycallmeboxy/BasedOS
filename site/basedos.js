// BasedOS's web docs: the "On this page" menu marks the section being read, and starts closed
// on a phone (open, it would push the text a screen down).
(() => {
  const heads = [...document.querySelectorAll("main h2[id]")];
  const items = new Map([...document.querySelectorAll(".menu a")]
    .map(a => [decodeURIComponent(a.getAttribute("href").slice(1)), a.parentElement]));
  const menu = document.querySelector(".menu details");
  if (menu && matchMedia("(max-width: 820px)").matches) menu.open = false;
  if (!items.size) return;

  let current = null;
  function update() {
    let cur = null;
    for (const h of heads) {
      if (h.getBoundingClientRect().top < innerHeight * 0.3) cur = h; else break;
    }
    if (cur !== current) {
      if (current && items.get(current.id)) items.get(current.id).classList.remove("on");
      if (cur && items.get(cur.id)) items.get(cur.id).classList.add("on");
      current = cur;
    }
  }
  addEventListener("scroll", update, { passive: true });
  addEventListener("resize", update);
  update();
})();
