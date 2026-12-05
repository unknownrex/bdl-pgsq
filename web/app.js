(function () {
  const STORAGE_DONE = "bdl_pgsql_done_chapters_v1";
  const STORAGE_THEME = "bdl_pgsql_theme_v1";

  let tocGroups = [];
  let flatChapters = [];
  let activeId = null;
  let contentCache = {};

  const tocNav = document.getElementById("tocNav");
  const articleRoot = document.getElementById("articleRoot");
  const pageTocList = document.getElementById("pageTocList");
  const searchInput = document.getElementById("searchInput");
  const progressText = document.getElementById("progressText");
  const progressFill = document.getElementById("progressFill");
  const markDoneBtn = document.getElementById("markDoneBtn");
  const prevBtn = document.getElementById("prevBtn");
  const nextBtn = document.getElementById("nextBtn");
  const sidebar = document.getElementById("sidebar");
  const backdrop = document.getElementById("sidebarBackdrop");

  function getDoneSet() {
    try {
      return new Set(JSON.parse(localStorage.getItem(STORAGE_DONE) || "[]"));
    } catch {
      return new Set();
    }
  }

  function saveDoneSet(set) {
    localStorage.setItem(STORAGE_DONE, JSON.stringify([...set]));
  }

  function updateProgressUI() {
    const done = getDoneSet();
    const total = flatChapters.length;
    const count = flatChapters.filter((c) => done.has(c.id)).length;
    progressText.textContent = `${count} / ${total} selesai`;
    progressFill.style.width = total > 0 ? `${Math.round((count / total) * 100)}%` : "0%";

    if (activeId) {
      const isDone = done.has(activeId);
      markDoneBtn.classList.toggle("is-done", isDone);
      markDoneBtn.textContent = isDone ? "✓ Bab Selesai Dipelajari" : "✓ Tandai Bab Ini Selesai";
    }
  }

  function renderSidebar(filterText = "") {
    const q = filterText.trim().toLowerCase();
    const done = getDoneSet();
    tocNav.innerHTML = "";
    let totalShown = 0;

    tocGroups.forEach((group) => {
      const matched = group.items.filter((item) => {
        if (!q) return true;
        const inTitle = item.title.toLowerCase().includes(q) || item.num.includes(q);
        const raw = contentCache[item.id] || (window.__DOCS_BUNDLE__ && window.__DOCS_BUNDLE__[item.id]) || "";
        const inBody = raw.toLowerCase().includes(q);
        return inTitle || inBody;
      });

      if (matched.length === 0) return;

      const gTitle = document.createElement("div");
      gTitle.className = "toc-group-title";
      gTitle.textContent = group.group;
      tocNav.appendChild(gTitle);

      matched.forEach((item) => {
        totalShown++;
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = `toc-item${item.id === activeId ? " active" : ""}`;
        btn.innerHTML =
          `<span class="toc-num">${item.num}</span>` +
          `<span>${item.title}</span>` +
          (done.has(item.id) ? `<span class="toc-check" title="Selesai">✓</span>` : "");
        btn.addEventListener("click", () => {
          selectChapter(item.id);
          closeMobileSidebar();
        });
        tocNav.appendChild(btn);
      });
    });

    if (totalShown === 0) {
      tocNav.innerHTML = `<div class="toc-empty">Tidak ada bab yang cocok dengan "${filterText}".</div>`;
    }
  }

  async function loadMarkdownText(chapter) {
    if (contentCache[chapter.id]) return contentCache[chapter.id];

    // Coba fetch live dulu (berjalan saat memakai HTTP server lokal)
    try {
      const res = await fetch(chapter.file, { cache: "no-store" });
      if (res.ok) {
        const txt = await res.text();
        contentCache[chapter.id] = txt;
        return txt;
      }
    } catch {
      // Fallback ke bundle offline jika dibuka via file://
    }

    if (window.__DOCS_BUNDLE__ && window.__DOCS_BUNDLE__[chapter.id]) {
      contentCache[chapter.id] = window.__DOCS_BUNDLE__[chapter.id];
      return window.__DOCS_BUNDLE__[chapter.id];
    }

    throw new Error(`Gagal memuat file ${chapter.file}`);
  }

  async function selectChapter(id, updateHash = true) {
    const idx = flatChapters.findIndex((c) => c.id === id);
    const chapter = idx >= 0 ? flatChapters[idx] : flatChapters[0];
    if (!chapter) return;

    activeId = chapter.id;
    if (updateHash) {
      history.replaceState(null, "", `#${chapter.id}`);
    }

    renderSidebar(searchInput.value);
    updateProgressUI();

    prevBtn.disabled = idx <= 0;
    nextBtn.disabled = idx >= flatChapters.length - 1;

    try {
      const md = await loadMarkdownText(chapter);
      const rendered = window.MarkdownLite.render(md);
      articleRoot.innerHTML = rendered.html;

      // Render right-side On-This-Page TOC
      pageTocList.innerHTML = "";
      rendered.headings.forEach((h) => {
        const li = document.createElement("li");
        if (h.level === 3) li.className = "sub-h3";
        const a = document.createElement("a");
        a.href = `#${h.id}`;
        a.textContent = h.text;
        a.addEventListener("click", (e) => {
          e.preventDefault();
          const target = document.getElementById(h.id);
          if (target) target.scrollIntoView({ behavior: "smooth", block: "start" });
        });
        li.appendChild(a);
        pageTocList.appendChild(li);
      });

      // Pasang handler tombol Copy Code
      articleRoot.querySelectorAll(".copy-btn").forEach((btn) => {
        btn.addEventListener("click", async () => {
          const codeEl = btn.closest(".code-block-wrap").querySelector("pre code");
          if (!codeEl) return;
          try {
            await navigator.clipboard.writeText(codeEl.textContent);
            const old = btn.textContent;
            btn.textContent = "Tersalin!";
            setTimeout(() => (btn.textContent = old), 1400);
          } catch {
            btn.textContent = "Gagal";
          }
        });
      });

      window.scrollTo({ top: 0, behavior: "instant" });
    } catch (err) {
      articleRoot.innerHTML = `<p>Terjadi kesalahan saat memuat materi: ${err.message}</p>`;
    }
  }

  function toggleTheme() {
    const html = document.documentElement;
    const next = html.getAttribute("data-theme") === "dark" ? "light" : "dark";
    html.setAttribute("data-theme", next);
    localStorage.setItem(STORAGE_THEME, next);
  }

  function closeMobileSidebar() {
    sidebar.classList.remove("open");
    backdrop.classList.remove("open");
  }

  async function init() {
    const savedTheme = localStorage.getItem(STORAGE_THEME);
    if (savedTheme === "light" || savedTheme === "dark") {
      document.documentElement.setAttribute("data-theme", savedTheme);
    }

    document.getElementById("themeToggle").addEventListener("click", toggleTheme);
    document.getElementById("themeToggleMobile").addEventListener("click", toggleTheme);

    document.getElementById("menuToggle").addEventListener("click", () => {
      sidebar.classList.toggle("open");
      backdrop.classList.toggle("open");
    });
    backdrop.addEventListener("click", closeMobileSidebar);

    searchInput.addEventListener("input", () => renderSidebar(searchInput.value));

    markDoneBtn.addEventListener("click", () => {
      if (!activeId) return;
      const done = getDoneSet();
      if (done.has(activeId)) done.delete(activeId);
      else done.add(activeId);
      saveDoneSet(done);
      updateProgressUI();
      renderSidebar(searchInput.value);
    });

    prevBtn.addEventListener("click", () => {
      const idx = flatChapters.findIndex((c) => c.id === activeId);
      if (idx > 0) selectChapter(flatChapters[idx - 1].id);
    });

    nextBtn.addEventListener("click", () => {
      const idx = flatChapters.findIndex((c) => c.id === activeId);
      if (idx < flatChapters.length - 1) selectChapter(flatChapters[idx + 1].id);
    });

    // Muat TOC dari toc.json atau fallback bundle
    try {
      const res = await fetch("toc.json", { cache: "no-store" });
      if (res.ok) tocGroups = await res.json();
    } catch {
      // ignore
    }
    if ((!tocGroups || tocGroups.length === 0) && window.__TOC_BUNDLE__) {
      tocGroups = window.__TOC_BUNDLE__;
    }

    flatChapters = tocGroups.flatMap((g) => g.items);

    const hashId = location.hash ? location.hash.slice(1) : "";
    const initial = flatChapters.some((c) => c.id === hashId) ? hashId : flatChapters[0]?.id;
    if (initial) {
      await selectChapter(initial, false);
    }
  }

  init();
})();
