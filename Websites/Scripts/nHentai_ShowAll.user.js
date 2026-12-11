// ==UserScript==
// @name            nHentai - Show all
// @version         1.3
// @downloadURL     https://raw.githubusercontent.com/ByKsTv/Everything/main/Websites/Scripts/nHentai_ShowAll.user.js
// @match           *://nhentai.net/*
// @grant           none
// ==/UserScript==

(function () {
  "use strict";

  let clicked = false;

  function clickShowAllButton() {
    if (clicked) return true;

    const buttons = document.querySelectorAll(
      "#show-all-images-container button.btn.secondary",
    );

    for (const button of buttons) {
      const label = button.querySelector(".label");
      const text = label?.textContent.replace(/\s+/g, " ").trim();

      if (text === "Show all") {
        console.log('Clicking "Show all" button...');

        button.click();
        clicked = true;

        observer.disconnect();
        return true;
      }
    }

    return false;
  }

  const observer = new MutationObserver(() => {
    clickShowAllButton();
  });

  function start() {
    if (clickShowAllButton()) return;

    observer.observe(document.documentElement, {
      childList: true,
      subtree: true,
      characterData: true,
    });
  }

  // Works whether the page has loaded or not.
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", start, {
      once: true,
    });
  } else {
    start();
  }
})();
