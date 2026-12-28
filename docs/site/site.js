(function () {
  "use strict";

  const root = document.documentElement;
  const mqDark = window.matchMedia("(prefers-color-scheme: dark)");
  const themeBtn = document.getElementById("themeToggle");
  const themeIcon = document.getElementById("themeIcon");
  const langBtn = document.getElementById("langToggle");

  function getSaved(key) {
    try {
      return localStorage.getItem(key);
    } catch {
      return null;
    }
  }

  function setSaved(key, val) {
    try {
      localStorage.setItem(key, val);
    } catch {
      /* private browsing */
    }
  }

  /* Theme toggle */
  let manualTheme = getSaved("qz-theme");
  function currentTheme() {
    if (manualTheme === "dark" || manualTheme === "light") return manualTheme;
    return mqDark.matches ? "dark" : "light";
  }

  function applyTheme() {
    const t = currentTheme();
    root.setAttribute("data-theme", t);
    if (themeBtn) {
      themeBtn.setAttribute("aria-pressed", String(t === "light"));
      themeBtn.setAttribute(
        "aria-label",
        t === "dark" ? "切换到浅色主题" : "切换到深色主题"
      );
    }
    if (themeIcon) {
      themeIcon.innerHTML =
        t === "dark"
          ? '<circle cx="12" cy="12" r="4"></circle><path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"></path>'
          : '<path d="M21 12.79A9 9 0 1 1 11.21 3 7 7 0 0 0 21 12.79z"></path>';
    }
  }

  if (themeBtn) {
    themeBtn.addEventListener("click", function () {
      manualTheme = currentTheme() === "dark" ? "light" : "dark";
      setSaved("qz-theme", manualTheme);
      applyTheme();
    });
  }
  if (mqDark.addEventListener) {
    mqDark.addEventListener("change", function () {
      if (!manualTheme) applyTheme();
    });
  }
  applyTheme();

  /* Bilingual toggle */
  let currentLang = getSaved("qz-lang") === "en" ? "en" : "zh";
  function applyLang(lang) {
    currentLang = lang === "en" ? "en" : "zh";
    root.lang = currentLang === "en" ? "en" : "zh-Hans";
    if (langBtn) {
      langBtn.textContent = currentLang === "en" ? "中文" : "EN";
      langBtn.setAttribute(
        "aria-label",
        currentLang === "en" ? "切换为中文" : "Switch to English"
      );
    }
    document.querySelectorAll("[data-zh][data-en]").forEach(function (el) {
      el.textContent = el.getAttribute(
        currentLang === "en" ? "data-en" : "data-zh"
      );
    });
    document.querySelectorAll("[data-zh-ph][data-en-ph]").forEach(function (el) {
      el.setAttribute(
        "placeholder",
        el.getAttribute(currentLang === "en" ? "data-en-ph" : "data-zh-ph")
      );
    });
    const navMenuLabel = currentLang === "en" ? "Menu" : "导航";
    document.querySelectorAll("nav[data-ts-menu]").forEach(function (nav) {
      nav.setAttribute("data-ts-menu", navMenuLabel);
      const foldBtn = nav.querySelector("button.ts-fold");
      if (foldBtn) {
        foldBtn.setAttribute("aria-label", navMenuLabel);
        const span = foldBtn.querySelector("span");
        if (span) span.textContent = navMenuLabel;
      }
    });
    document.dispatchEvent(
      new CustomEvent("qz:langchange", { detail: { lang: currentLang } })
    );
  }

  if (langBtn) {
    langBtn.addEventListener("click", function () {
      const next = currentLang === "zh" ? "en" : "zh";
      setSaved("qz-lang", next);
      applyLang(next);
    });
    applyLang(currentLang);
  }

  /* Copy-to-clipboard buttons */
  document.querySelectorAll("[data-copy-target]").forEach(function (btn) {
    btn.addEventListener("click", function () {
      const id = btn.getAttribute("data-copy-target");
      const target = id ? document.getElementById(id) : null;
      if (!target) return;
      const text = target.innerText || target.textContent || "";
      const original = btn.textContent;
      function done(ok) {
        btn.textContent =
          currentLang === "en"
            ? ok
              ? "Copied"
              : "Copy failed"
            : ok
              ? "已复制"
              : "复制失败";
        window.setTimeout(function () {
          btn.textContent = original;
        }, 1800);
      }
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(
          function () {
            done(true);
          },
          function () {
            fallbackCopy(text, done);
          }
        );
      } else {
        fallbackCopy(text, done);
      }
    });
  });

  function fallbackCopy(text, cb) {
    try {
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.setAttribute("readonly", "");
      ta.style.position = "fixed";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.select();
      const ok = document.execCommand("copy");
      document.body.removeChild(ta);
      cb(ok);
    } catch {
      cb(false);
    }
  }

  /* Doc TOC active tracking + mobile details close */
  const tocLinks = Array.from(document.querySelectorAll(".doc-toc-list a"));
  if (tocLinks.length > 0 && "IntersectionObserver" in window) {
    const byId = new Map();
    const targets = [];
    tocLinks.forEach(function (a) {
      const href = a.getAttribute("href") || "";
      if (!href.startsWith("#")) return;
      const id = decodeURIComponent(href.slice(1));
      const h = document.getElementById(id);
      if (h) {
        byId.set(id, a);
        targets.push(h);
      }
    });
    if (targets.length > 0) {
      const observer = new IntersectionObserver(
        function (entries) {
          entries.forEach(function (entry) {
            if (!entry.isIntersecting) return;
            tocLinks.forEach(function (l) {
              l.classList.remove("is-active");
            });
            const match = byId.get(entry.target.id);
            if (match) match.classList.add("is-active");
          });
        },
        { rootMargin: "-15% 0px -70% 0px", threshold: 0 }
      );
      targets.forEach(function (el) {
        observer.observe(el);
      });
    }
  }

  const mobileToc = document.querySelector(".doc-toc-mobile");
  if (mobileToc) {
    mobileToc.querySelectorAll("a").forEach(function (a) {
      a.addEventListener("click", function () {
        mobileToc.open = false;
      });
    });
  }

  /* Live documentation filter on docs.html */
  const searchInput = document.getElementById("docsSearch");
  const countEl = document.getElementById("docsCount");
  const emptyEl = document.getElementById("docsEmpty");
  if (searchInput) {
    const groups = Array.from(document.querySelectorAll(".docs-group"));
    const items = Array.from(document.querySelectorAll(".docs-group-list li"));
    const total = items.length;

    function filterDocs() {
      const q = (searchInput.value || "").trim().toLowerCase();
      let shown = 0;
      groups.forEach(function (group) {
        let groupShown = 0;
        group.querySelectorAll(".docs-group-list li").forEach(function (li) {
          const hay = (li.getAttribute("data-search") || "").toLowerCase();
          const hit = !q || hay.includes(q);
          li.hidden = !hit;
          if (hit) {
            shown += 1;
            groupShown += 1;
          }
        });
        group.hidden = groupShown === 0;
      });
      if (countEl) {
        countEl.textContent =
          currentLang === "en"
            ? q
              ? shown + " of " + total + " docs"
              : total + " docs"
            : q
              ? shown + " / " + total + " 篇"
              : "共 " + total + " 篇";
      }
      if (emptyEl) {
        emptyEl.hidden = shown !== 0;
      }
    }

    searchInput.addEventListener("input", filterDocs);
    document.addEventListener("qz:langchange", filterDocs);
    filterDocs();
  }
})();
