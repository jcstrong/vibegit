(() => {
  "use strict";

  const root = document.getElementById("doc-root");
  const bridge = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.gitwishMarkdown;

  function postToSwift(payload) {
    if (bridge && typeof bridge.postMessage === "function") {
      bridge.postMessage(payload);
    }
  }

  // ---- Application State ----
  const state = {
    version: 0,
    filePath: "",
    blocks: [],
    isEditable: false,
    repoToken: "",
    markdownDir: "",
    allowRemoteImages: true,
    pointerDown: null,
    activeEdit: null, // { blockIndex, blockID, filePath, startLine, endLine, kind, initialText, prefersTabIndent, shellEl, textareaEl, isComposing, lastCompositionEnd, hasSentDraft, pendingBlurCommit }
    pendingOpenRequests: new Map(),
    pendingPasteRequests: new Map(),
    pendingScrollAnchor: null, // { type: "block", blockIndex, oldTop, fallbackY } | { type: "scrollY", y }
    requestSeq: 0,
    findQuery: null
  };

  // ---- Lazy Code Highlighting (IntersectionObserver) ----
  const highlightObserver = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      const pre = entry.target;
      highlightObserver.unobserve(pre);
      highlightPreElement(pre);
    }
  }, { rootMargin: "300px 0px" });

  function highlightPreElement(pre) {
    if (!window.hljs || pre.dataset.vgHighlighted === "1") return;
    const code = pre.querySelector("code");
    if (!code) return;
    const langAttr = (pre.getAttribute("lang") || "").trim().toLowerCase();
    if (langAttr && !code.className.includes("language-")) {
      code.classList.add("language-" + langAttr);
    }
    try {
      window.hljs.highlightElement(code);
      pre.dataset.vgHighlighted = "1";
    } catch (_) {
      // Unknown language: keep plain code styling
    }
  }

  function observeCodeBlocks(container) {
    const pres = container.querySelectorAll("pre");
    for (const pre of pres) {
      if (pre.dataset.vgHighlighted !== "1") {
        highlightObserver.observe(pre);
      }
    }
  }

  // ---- Relative Path Resolution & GitHub-Strict DOMPurify Configuration ----
  function resolveRepoRelativePath(rawUrl) {
    if (!rawUrl) return null;
    const trimmed = rawUrl.trim();
    if (!trimmed || trimmed.startsWith("#")) return null;
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(trimmed) || trimmed.startsWith("//")) {
      return null;
    }

    // Preserve `#hash` (e.g. #gh-dark-mode-only) and `?query`
    let pathPart = trimmed;
    let suffix = "";
    const hashIdx = pathPart.indexOf("#");
    if (hashIdx >= 0) {
      suffix = pathPart.slice(hashIdx);
      pathPart = pathPart.slice(0, hashIdx);
    }
    const queryIdx = pathPart.indexOf("?");
    if (queryIdx >= 0) {
      suffix = pathPart.slice(queryIdx) + suffix;
      pathPart = pathPart.slice(0, queryIdx);
    }

    const baseParts = pathPart.startsWith("/")
      ? []
      : (state.markdownDir ? state.markdownDir.split("/").filter(Boolean) : []);
    const relParts = pathPart.split("/").filter(Boolean);
    const out = baseParts.slice();

    for (const seg of relParts) {
      if (seg === ".") continue;
      if (seg === "..") {
        if (out.length === 0) return null;
        out.pop();
      } else {
        out.push(seg);
      }
    }

    if (out.length === 0) return null;
    return {
      relPath: out.join("/"),
      suffix
    };
  }

  function rewriteImageURL(rawUrl) {
    if (!rawUrl) return null;
    const trimmed = rawUrl.trim();
    if (/^https?:\/\//i.test(trimmed)) {
      return state.allowRemoteImages ? trimmed : "";
    }
    if (/^data:image\//i.test(trimmed)) {
      return trimmed;
    }
    if (trimmed.startsWith("gitwish-repo://") || trimmed.startsWith("gitwish-app://")) {
      return trimmed;
    }
    const resolved = resolveRepoRelativePath(trimmed);
    if (!resolved || !state.repoToken) return "";
    const encoded = resolved.relPath.split("/").map(encodeURIComponent).join("/");
    return `gitwish-repo://${state.repoToken}/${encoded}${resolved.suffix}`;
  }

  function rewriteSrcset(rawSrcset) {
    if (!rawSrcset) return "";
    return rawSrcset
      .split(",")
      .map((entry) => {
        const parts = entry.trim().split(/\s+/);
        if (parts.length === 0 || !parts[0]) return "";
        const rewritten = rewriteImageURL(parts[0]);
        if (!rewritten) return "";
        parts[0] = rewritten;
        return parts.join(" ");
      })
      .filter(Boolean)
      .join(", ");
  }

  function setupDOMPurify() {
    if (!window.DOMPurify || window.DOMPurify.__vgConfigured) return;
    window.DOMPurify.__vgConfigured = true;

    window.DOMPurify.addHook("uponSanitizeElement", (node, data) => {
      if (!node || node.nodeType !== 1) return;
      const tag = (data.tagName || "").toLowerCase();
      if (tag === "input") {
        const isTaskCheckbox =
          node.getAttribute("type") === "checkbox" &&
          node.classList.contains("task-list-item-checkbox");
        if (!isTaskCheckbox) {
          node.remove();
        }
      }
    });

    window.DOMPurify.addHook("uponSanitizeAttribute", (node, data) => {
      const attr = (data.attrName || "").toLowerCase();
      const tag = (node.tagName || "").toLowerCase();

      if (attr === "style") {
        data.keepAttr = false;
        return;
      }

      if (attr === "id" || attr === "name") {
        const val = (data.attrValue || "").trim();
        if (val && !val.startsWith("user-content-")) {
          data.attrValue = "user-content-" + val;
        }
      }

      if (attr === "src" && (tag === "img" || tag === "source")) {
        if (tag === "img") {
          node.setAttribute("data-vg-raw-src", data.attrValue || "");
        }
        const rewritten = rewriteImageURL(data.attrValue);
        if (rewritten) {
          data.attrValue = rewritten;
        } else {
          data.keepAttr = false;
        }
      }

      if (attr === "srcset" && (tag === "img" || tag === "source")) {
        const rewritten = rewriteSrcset(data.attrValue);
        if (rewritten) {
          data.attrValue = rewritten;
        } else {
          data.keepAttr = false;
        }
      }

      if (attr === "href" && tag === "a") {
        const val = (data.attrValue || "").trim();
        if (/^(javascript|vbscript|data|gitwish-repo|gitwish-app):/i.test(val)) {
          data.keepAttr = false;
        }
      }
    });
  }

  function sanitizeBlockHTML(rawHTML) {
    setupDOMPurify();
    if (!window.DOMPurify) return rawHTML;
    return window.DOMPurify.sanitize(rawHTML, {
      ALLOWED_URI_REGEXP: /^(?:(?:(?:f|ht)tps?|mailto|tel|callto|sms|cid|xmpp|gitwish-repo|gitwish-app):|[^a-z]|[a-z+.\-]+(?:[^a-z+.\-:]|$))/i,
      USE_PROFILES: { html: true, svg: true, svgFilters: false },
      ADD_TAGS: ["details", "summary", "picture", "source", "kbd", "sub", "sup", "section", "input", "svg", "path"],
      ADD_ATTR: [
        "align", "width", "height", "open", "colspan", "rowspan", "dir",
        "data-sourcepos", "data-footnotes", "data-vg-raw-src", "lang", "media", "srcset",
        "type", "checked", "disabled", "viewBox", "aria-hidden", "d", "target"
      ],
      FORBID_TAGS: ["script", "style", "iframe", "object", "embed", "form", "base", "meta", "link", "textarea", "select", "button"],
      FORBID_ATTR: ["style", "srcdoc", "formaction"]
    });
  }

  // ---- Block Reconciliation (Keyed DOM Patch) ----
  function captureDetailsOpenStates(container) {
    const states = [];
    const details = container.querySelectorAll("details");
    for (const d of details) {
      states.push(d.hasAttribute("open"));
    }
    return states;
  }

  function restoreDetailsOpenStates(container, states) {
    if (!states || states.length === 0) return;
    const details = container.querySelectorAll("details");
    for (let i = 0; i < Math.min(details.length, states.length); i++) {
      if (states[i]) details[i].setAttribute("open", "");
      else details[i].removeAttribute("open");
    }
  }

  function configureCheckboxes(container, editable) {
    const boxes = container.querySelectorAll("input.task-list-item-checkbox");
    for (const box of boxes) {
      if (editable) {
        box.removeAttribute("disabled");
      } else {
        box.setAttribute("disabled", "");
      }
    }
  }

  function blockRenderKey(block) {
    return `${block.htmlHash}|${state.repoToken}|${state.markdownDir}|${state.allowRemoteImages ? 1 : 0}`;
  }

  function createBlockWrapper(block, index) {
    const wrapper = document.createElement("div");
    wrapper.className = "vg-block";
    wrapper.dataset.blockIndex = String(index);
    wrapper.dataset.blockId = block.blockID;
    wrapper.dataset.startLine = String(block.startLine);
    wrapper.dataset.endLine = String(block.endLine);
    wrapper.dataset.kind = block.kind;
    wrapper.dataset.readonlyHtml = block.isReadOnlyHTML ? "1" : "0";
    wrapper.dataset.htmlHash = blockRenderKey(block);
    if (block.isReadOnlyHTML) {
      wrapper.classList.add("vg-readonly-html");
    }

    if (state.isEditable) {
      wrapper.classList.add("vg-editable");
      const editBtn = document.createElement("button");
      editBtn.type = "button";
      editBtn.className = "vg-edit-trigger";
      editBtn.title = block.isReadOnlyHTML ? "此 HTML 块需在源码中编辑" : "点击编辑此块源码";
      editBtn.textContent = "✎";
      editBtn.addEventListener("click", (ev) => {
        ev.preventDefault();
        ev.stopPropagation();
        const curIdx = Number(wrapper.dataset.blockIndex);
        requestOpenBlockEdit(curIdx, null, null);
      });
      wrapper.appendChild(editBtn);
    }

    applyGitChangeClass(wrapper, block.gitChange);

    const content = document.createElement("div");
    content.className = "vg-block-content";
    content.innerHTML = sanitizeBlockHTML(block.html);
    configureCheckboxes(content, state.isEditable);
    wrapper.appendChild(content);
    observeCodeBlocks(content);
    return wrapper;
  }

  function applyGitChangeClass(wrapper, gitChange) {
    wrapper.classList.remove("vg-git-added", "vg-git-modified", "vg-git-deleted");
    if (gitChange === "added") wrapper.classList.add("vg-git-added");
    else if (gitChange === "modified") wrapper.classList.add("vg-git-modified");
    else if (gitChange === "deleted") wrapper.classList.add("vg-git-deleted");
  }

  function renderEmptyDocumentHint() {
    root.innerHTML = "";
    const hint = document.createElement("div");
    hint.className = "vg-empty-doc-hint";
    hint.textContent = state.isEditable
      ? "空白 Markdown 文档 — 点击此处开始写作"
      : "空白 Markdown 文档";
    if (state.isEditable) {
      hint.addEventListener("click", () => {
        openInlineEditorAtEmptyDoc();
      });
    }
    root.appendChild(hint);
  }

  window.vgApplyDocument = function (envelope) {
    state.version = envelope.version;
    state.filePath = envelope.filePath || "";
    state.isEditable = !!envelope.isEditable;
    state.repoToken = envelope.repoToken || "";
    state.markdownDir = envelope.markdownDir || "";
    state.allowRemoteImages = envelope.allowRemoteImages !== false;
    applyAppearance(envelope.isDark, envelope.fontSize);

    const newBlocks = Array.isArray(envelope.blocks) ? envelope.blocks : [];
    const changedSet = new Set(Array.isArray(envelope.changedBlockIDs) ? envelope.changedBlockIDs : []);
    state.blocks = newBlocks;

    // If user is currently editing a block inside <textarea>, keep the active editor alive
    // while reconciling all surrounding blocks without disturbing caret or IME composition.
    const active = state.activeEdit;

    if (newBlocks.length === 0 && !active) {
      renderEmptyDocumentHint();
      return;
    }

    // Remove empty hint if present
    const emptyHint = root.querySelector(".vg-empty-doc-hint");
    if (emptyHint) emptyHint.remove();

    const existingNodes = Array.from(root.children).filter((el) => el.classList.contains("vg-block"));

    // Preserve active block's viewport anchor if present
    let anchorEl = active ? active.wrapperEl : null;
    let oldAnchorTop = anchorEl ? anchorEl.getBoundingClientRect().top : null;

    for (let i = 0; i < newBlocks.length; i++) {
      const block = newBlocks[i];
      const existing = existingNodes[i];

      if (active && existing && existing === active.wrapperEl) {
        // Keep active editor wrapper intact; just sync metadata line numbers
        existing.dataset.blockIndex = String(i);
        existing.dataset.blockId = block.blockID;
        existing.dataset.startLine = String(block.startLine);
        existing.dataset.endLine = String(block.endLine);
        active.blockIndex = i;
        active.startLine = block.startLine;
        active.endLine = block.endLine;
        applyGitChangeClass(existing, block.gitChange);
        continue;
      }

      if (existing) {
        existing.dataset.blockIndex = String(i);
        existing.dataset.blockId = block.blockID;
        existing.dataset.startLine = String(block.startLine);
        existing.dataset.endLine = String(block.endLine);
        existing.dataset.kind = block.kind;
        existing.dataset.readonlyHtml = block.isReadOnlyHTML ? "1" : "0";
        existing.classList.toggle("vg-readonly-html", !!block.isReadOnlyHTML);
        applyGitChangeClass(existing, block.gitChange);

        const wantsEditable = state.isEditable;
        existing.classList.toggle("vg-editable", wantsEditable);
        const existingBtn = existing.querySelector(":scope > .vg-edit-trigger");
        if (wantsEditable && !existingBtn) {
          const editBtn = document.createElement("button");
          editBtn.type = "button";
          editBtn.className = "vg-edit-trigger";
          editBtn.title = block.isReadOnlyHTML ? "此 HTML 块需在源码中编辑" : "点击编辑此块源码";
          editBtn.textContent = "✎";
          editBtn.addEventListener("click", (ev) => {
            ev.preventDefault();
            ev.stopPropagation();
            requestOpenBlockEdit(Number(existing.dataset.blockIndex), null, null);
          });
          existing.insertBefore(editBtn, existing.firstChild);
        } else if (wantsEditable && existingBtn) {
          existingBtn.title = block.isReadOnlyHTML ? "此 HTML 块需在源码中编辑" : "点击编辑此块源码";
        } else if (!wantsEditable && existingBtn) {
          existingBtn.remove();
        }

        const prevHash = existing.dataset.htmlHash;
        const nextHash = blockRenderKey(block);
        if (prevHash !== nextHash) {
          existing.dataset.htmlHash = nextHash;
          let content = existing.querySelector(":scope > .vg-block-content");
          if (!content) {
            content = document.createElement("div");
            content.className = "vg-block-content";
            existing.appendChild(content);
          }
          const detailStates = captureDetailsOpenStates(content);
          content.innerHTML = sanitizeBlockHTML(block.html);
          restoreDetailsOpenStates(content, detailStates);
          configureCheckboxes(content, wantsEditable);
          observeCodeBlocks(content);
        } else {
          const content = existing.querySelector(":scope > .vg-block-content");
          if (content) configureCheckboxes(content, wantsEditable);
        }

        if (changedSet.has(block.blockID)) {
          existing.classList.remove("vg-ai-changed");
          void existing.offsetWidth;
          existing.classList.add("vg-ai-changed");
        }
      } else {
        const created = createBlockWrapper(block, i);
        if (changedSet.has(block.blockID)) {
          created.classList.add("vg-ai-changed");
        }
        root.appendChild(created);
      }
    }

    // Remove excess trailing block wrappers
    for (let i = existingNodes.length - 1; i >= newBlocks.length; i--) {
      const node = existingNodes[i];
      if (active && node === active.wrapperEl) continue;
      node.remove();
    }

    if (anchorEl && oldAnchorTop !== null) {
      const newTop = anchorEl.getBoundingClientRect().top;
      if (Math.abs(newTop - oldAnchorTop) > 1) {
        window.scrollBy(0, newTop - oldAnchorTop);
      }
    }

    if (state.pendingScrollAnchor) {
      const pending = state.pendingScrollAnchor;
      state.pendingScrollAnchor = null;
      if (pending.type === "block") {
        const blocksNow = Array.from(root.children).filter((el) => el.classList.contains("vg-block"));
        const targetEl = blocksNow[pending.blockIndex];
        if (targetEl) {
          const newTop = targetEl.getBoundingClientRect().top;
          if (Math.abs(newTop - pending.oldTop) > 1) {
            window.scrollBy(0, newTop - pending.oldTop);
          }
        } else if (typeof pending.fallbackY === "number") {
          window.scrollTo(window.scrollX, pending.fallbackY);
        }
      } else if (pending.type === "scrollY" && typeof pending.y === "number") {
        window.scrollTo(window.scrollX, pending.y);
      }
    }

    if (state.findQuery && state.findQuery.query) {
      applyFindHighlights(state.findQuery);
    }
  };

  function applyAppearance(isDark, fontSize) {
    document.documentElement.dataset.theme = isDark ? "dark" : "light";
    if (typeof fontSize === "number" && fontSize >= 10 && fontSize <= 28) {
      document.documentElement.style.setProperty("--vg-doc-font-size", Math.round(fontSize + 2) + "px");
    }
  }

  window.vgUpdateAppearance = function (payload) {
    applyAppearance(payload.isDark, payload.fontSize);
  };

  window.vgScrollToAnchor = function (payload) {
    const rawId = payload && payload.anchorID;
    if (!rawId) return;
    const target =
      document.getElementById(rawId) ||
      document.getElementById("user-content-" + rawId);
    if (target) {
      target.scrollIntoView({ behavior: "smooth", block: "start" });
    }
  };

  window.vgScrollToLine = function (payload) {
    const line = payload && payload.line;
    if (!line) return;
    const blockWrappers = root.querySelectorAll(":scope > .vg-block");
    for (const w of blockWrappers) {
      const s = Number(w.dataset.startLine || "0");
      const e = Number(w.dataset.endLine || "0");
      if (line >= s && line <= e) {
        w.scrollIntoView({ behavior: "smooth", block: "center" });
        w.classList.remove("vg-ai-changed");
        void w.offsetWidth;
        w.classList.add("vg-ai-changed");
        return;
      }
    }
  };

  window.vgRefreshImages = function (payload) {
    const paths = (payload && payload.paths) || [];
    if (!paths.length) return;
    const stamp = Date.now();
    const imgs = root.querySelectorAll("img");
    for (const img of imgs) {
      const src = img.getAttribute("src") || "";
      if (!src.startsWith("gitwish-repo://")) continue;
      for (const rel of paths) {
        const encoded = rel.split("/").map(encodeURIComponent).join("/");
        if (src.includes("/" + encoded)) {
          const hashIdx = src.indexOf("#");
          const hash = hashIdx >= 0 ? src.slice(hashIdx) : "";
          const base = (hashIdx >= 0 ? src.slice(0, hashIdx) : src).split("?")[0];
          img.setAttribute("src", `${base}?v=${stamp}${hash}`);
          break;
        }
      }
    }
  };

  // ---- Block-Level In-Place <textarea> Editor ----
  function requestOpenBlockEdit(blockIndex, clickHint, edgeFocus) {
    if (!state.isEditable) return;
    if (blockIndex < 0 || blockIndex >= state.blocks.length) return;

    hideSelectionToolbar();
    hideImageContextMenu();

    // Commit any currently active block before opening the next one
    if (state.activeEdit) {
      if (state.activeEdit.blockIndex === blockIndex) {
        state.activeEdit.textareaEl.focus();
        return;
      }
      commitActiveBlock(false, false);
    }

    const block = state.blocks[blockIndex];

    // Graceful degradation: malformed/unsafe HTML blocks open directly in Source mode
    if (block.isReadOnlyHTML) {
      postToSwift({
        type: "requestSourceMode",
        startLine: block.startLine,
        endLine: block.endLine,
        reason: "malformedHTML"
      });
      return;
    }

    const reqID = "open-" + (++state.requestSeq);
    state.pendingOpenRequests.set(reqID, {
      blockIndex,
      blockID: block.blockID,
      startLine: block.startLine,
      endLine: block.endLine,
      kind: block.kind,
      clickHint,
      edgeFocus
    });

    postToSwift({
      type: "openBlock",
      requestID: reqID,
      blockID: block.blockID,
      startLine: block.startLine,
      endLine: block.endLine
    });
  }

  window.vgResolveOpenBlock = function (payload) {
    const meta = state.pendingOpenRequests.get(payload.requestID);
    if (!meta) return;
    state.pendingOpenRequests.delete(payload.requestID);

    const wrappers = Array.from(root.children).filter((el) => el.classList.contains("vg-block"));
    const wrapperEl = wrappers[meta.blockIndex];
    if (!wrapperEl) return;

    mountTextareaEditor(
      wrapperEl,
      meta,
      payload.rawText || "",
      !!payload.prefersTabIndent
    );
  };

  function openInlineEditorAtEmptyDoc() {
    if (!state.isEditable) return;
    root.innerHTML = "";
    const wrapperEl = document.createElement("div");
    wrapperEl.className = "vg-block vg-editable";
    wrapperEl.dataset.blockIndex = "0";
    wrapperEl.dataset.blockId = "b-0-paragraph";
    wrapperEl.dataset.startLine = "1";
    wrapperEl.dataset.endLine = "1";
    wrapperEl.dataset.kind = "paragraph";
    root.appendChild(wrapperEl);

    mountTextareaEditor(
      wrapperEl,
      {
        blockIndex: 0,
        blockID: "b-0-paragraph",
        startLine: 1,
        endLine: 1,
        kind: "paragraph",
        clickHint: null,
        edgeFocus: "start"
      },
      "",
      false
    );
  }

  function autoSizeTextarea(textarea) {
    textarea.style.height = "auto";
    textarea.style.height = Math.max(28, textarea.scrollHeight) + "px";
  }

  function resolveInitialCaretOffset(rawText, startLine, clickHint, edgeFocus) {
    if (edgeFocus === "start") return 0;
    if (edgeFocus === "end") return rawText.length;
    if (!clickHint) return rawText.length;

    const lines = rawText.split("\n");
    const relLineIdx = Math.max(
      0,
      Math.min(lines.length - 1, (clickHint.clickedLine || startLine) - startLine)
    );

    let lineStartOffset = 0;
    for (let i = 0; i < relLineIdx; i++) {
      lineStartOffset += lines[i].length + 1;
    }

    const lineText = lines[relLineIdx] || "";
    const snippet = (clickHint.snippet || "").trim();
    if (snippet.length >= 2) {
      const idx = lineText.indexOf(snippet);
      if (idx >= 0) {
        return lineStartOffset + idx + Math.min(clickHint.snippetAnchorOffset || 0, snippet.length);
      }
      // Search nearby lines if cmark sourcepos was slightly broader
      const globalIdx = rawText.indexOf(snippet, Math.max(0, lineStartOffset - 40));
      if (globalIdx >= 0) {
        return globalIdx + Math.min(clickHint.snippetAnchorOffset || 0, snippet.length);
      }
    }
    return lineStartOffset;
  }

  function mountTextareaEditor(wrapperEl, meta, rawText, prefersTabIndent) {
    const oldTop = wrapperEl.getBoundingClientRect().top;

    const contentEl = wrapperEl.querySelector(":scope > .vg-block-content");
    if (contentEl) contentEl.style.display = "none";
    const triggerEl = wrapperEl.querySelector(":scope > .vg-edit-trigger");
    if (triggerEl) triggerEl.style.display = "none";

    const shell = document.createElement("div");
    shell.className = "vg-editor-shell";

    const textarea = document.createElement("textarea");
    textarea.className = "vg-block-textarea";
    textarea.spellcheck = false;
    textarea.autocomplete = "off";
    textarea.autocapitalize = "off";
    textarea.value = rawText;

    if (meta.kind.startsWith("heading")) {
      textarea.classList.add("vg-kind-" + meta.kind);
    } else if (
      meta.kind === "codeBlock" ||
      meta.kind === "table" ||
      meta.kind === "htmlBlock" ||
      meta.kind === "htmlGroup" ||
      meta.kind === "meta"
    ) {
      textarea.classList.add("vg-kind-code");
    }

    const footer = document.createElement("div");
    footer.className = "vg-editor-footer";
    const hintSpan = document.createElement("span");
    hintSpan.textContent = `L${meta.startLine}${meta.endLine > meta.startLine ? "–L" + meta.endLine : ""} · Esc / ⌘↩ 完成 · ⌘S 保存`;
    const actions = document.createElement("span");
    actions.className = "vg-editor-footer-actions";

    const sourceBtn = document.createElement("button");
    sourceBtn.type = "button";
    sourceBtn.className = "vg-editor-btn";
    sourceBtn.textContent = "在源码中编辑";
    sourceBtn.addEventListener("mousedown", (e) => e.preventDefault());
    sourceBtn.addEventListener("click", () => {
      const startLine = state.activeEdit ? state.activeEdit.startLine : meta.startLine;
      const endLine = state.activeEdit ? state.activeEdit.endLine : meta.endLine;
      commitActiveBlock(false, false);
      postToSwift({ type: "requestSourceMode", startLine, endLine });
    });

    const doneBtn = document.createElement("button");
    doneBtn.type = "button";
    doneBtn.className = "vg-editor-btn";
    doneBtn.textContent = "完成";
    doneBtn.addEventListener("mousedown", (e) => e.preventDefault());
    doneBtn.addEventListener("click", () => {
      commitActiveBlock(true, false);
    });

    actions.appendChild(sourceBtn);
    actions.appendChild(doneBtn);
    footer.appendChild(hintSpan);
    footer.appendChild(actions);

    shell.appendChild(textarea);
    shell.appendChild(footer);
    wrapperEl.appendChild(shell);

    autoSizeTextarea(textarea);

    // Anchor viewport top so block swap never jumps vertically
    const newTop = wrapperEl.getBoundingClientRect().top;
    if (Math.abs(newTop - oldTop) > 1) {
      window.scrollBy(0, newTop - oldTop);
    }

    const editCtx = {
      blockIndex: meta.blockIndex,
      blockID: meta.blockID,
      filePath: state.filePath,
      startLine: meta.startLine,
      endLine: meta.endLine,
      kind: meta.kind,
      initialText: rawText,
      prefersTabIndent,
      wrapperEl,
      contentEl,
      triggerEl,
      shellEl: shell,
      textareaEl: textarea,
      isComposing: false,
      lastCompositionEnd: 0,
      draftTimer: null,
      hasSentDraft: false,
      pendingBlurCommit: false
    };
    state.activeEdit = editCtx;
    postToSwift({ type: "editingStateChanged", isEditing: true });

    // IME composition tracking (protects macOS Pinyin / Sogou / WeChat / Japanese Kana)
    textarea.addEventListener("compositionstart", () => {
      editCtx.isComposing = true;
    });
    textarea.addEventListener("compositionend", () => {
      editCtx.isComposing = false;
      editCtx.lastCompositionEnd = performance.now();
    });

    textarea.addEventListener("input", () => {
      autoSizeTextarea(textarea);
      scheduleDraftSync(editCtx);
    });

    textarea.addEventListener("keydown", (e) => handleTextareaKeydown(e, editCtx));
    textarea.addEventListener("paste", (e) => handleTextareaPaste(e, editCtx));
    textarea.addEventListener("blur", () => {
      if (state.activeEdit !== editCtx) return;
      if (state.pointerDown) {
        editCtx.pendingBlurCommit = true;
        return;
      }
      commitActiveBlock(true, false);
    });

    // Place caret accurately and focus without scrolling (strictly zero jump)
    const stableY = window.scrollY;
    const caretOffset = resolveInitialCaretOffset(
      rawText,
      meta.startLine,
      meta.clickHint,
      meta.edgeFocus
    );
    textarea.focus({ preventScroll: true });
    textarea.setSelectionRange(caretOffset, caretOffset);
    if (Math.abs(window.scrollY - stableY) > 1) {
      window.scrollTo(window.scrollX, stableY);
    }
  }

  function scheduleDraftSync(editCtx) {
    if (editCtx.draftTimer) clearTimeout(editCtx.draftTimer);
    editCtx.draftTimer = setTimeout(() => {
      editCtx.draftTimer = null;
      if (state.activeEdit !== editCtx) return;
      editCtx.hasSentDraft = true;
      postToSwift({
        type: "draftChanged",
        filePath: editCtx.filePath,
        startLine: editCtx.startLine,
        endLine: editCtx.endLine,
        text: editCtx.textareaEl.value
      });
    }, 150);
  }

  function isIMEActive(e, editCtx) {
    if (editCtx.isComposing || e.isComposing || e.keyCode === 229) return true;
    if (performance.now() - editCtx.lastCompositionEnd < 100) return true;
    return false;
  }

  function insertTextAtCaret(textarea, text, replaceStart, replaceEnd) {
    const start = replaceStart !== undefined ? replaceStart : textarea.selectionStart;
    const end = replaceEnd !== undefined ? replaceEnd : textarea.selectionEnd;
    textarea.setSelectionRange(start, end);
    // Use execCommand('insertText') when supported so native browser Undo stack tracks the edit!
    const ok = document.execCommand && document.execCommand("insertText", false, text);
    if (!ok) {
      const val = textarea.value;
      textarea.value = val.slice(0, start) + text + val.slice(end);
      const pos = start + text.length;
      textarea.setSelectionRange(pos, pos);
      textarea.dispatchEvent(new Event("input", { bubbles: true }));
    }
    autoSizeTextarea(textarea);
  }

  function handleTextareaKeydown(e, editCtx) {
    const ta = editCtx.textareaEl;

    // 1. Always yield to active IME composition!
    if (isIMEActive(e, editCtx)) return;

    // 2. Cmd+S -> commit draft and save in Swift
    if ((e.metaKey || e.ctrlKey) && !e.shiftKey && e.key.toLowerCase() === "s") {
      e.preventDefault();
      commitActiveBlock(false, false);
      postToSwift({ type: "requestSave" });
      return;
    }

    // 3. Cmd+F -> open GitWish floating find bar
    if ((e.metaKey || e.ctrlKey) && !e.shiftKey && e.key.toLowerCase() === "f") {
      e.preventDefault();
      postToSwift({ type: "requestFind" });
      return;
    }

    // 4. Inside <textarea>, Cmd+Z / Cmd+Shift+Z ALWAYS use browser-native input undo/redo.
    if (e.metaKey && e.key.toLowerCase() === "z") {
      return;
    }

    // 5. Esc or Cmd+Enter -> commit & return to rendered view
    if (e.key === "Escape" || ((e.metaKey || e.ctrlKey) && e.key === "Enter")) {
      e.preventDefault();
      commitActiveBlock(true, false);
      return;
    }

    // 6. Faithful Tab / Shift+Tab
    if (e.key === "Tab") {
      e.preventDefault();
      handleFaithfulTab(e.shiftKey, editCtx);
      return;
    }

    // 7. Faithful Enter (verbatim leading whitespace copy + GFM list/blockquote continuation)
    if (e.key === "Enter" && !e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey) {
      if (handleFaithfulEnter(editCtx)) {
        e.preventDefault();
      }
    }
  }

  function handleFaithfulTab(isShift, editCtx) {
    const ta = editCtx.textareaEl;
    const val = ta.value;
    const selStart = ta.selectionStart;
    const selEnd = ta.selectionEnd;

    // Inside GFM table block: Tab jumps to next pipe cell without reformatting any spaces!
    if (editCtx.kind === "table" && selStart === selEnd) {
      if (!isShift) {
        const nextPipe = val.indexOf("|", selStart);
        if (nextPipe >= 0 && nextPipe + 1 < val.length) {
          let target = nextPipe + 1;
          while (target < val.length && val[target] === " ") target++;
          ta.setSelectionRange(target, target);
          return;
        }
      } else {
        const prevPipe = val.lastIndexOf("|", Math.max(0, selStart - 2));
        if (prevPipe >= 0) {
          let target = prevPipe + 1;
          while (target < val.length && val[target] === " ") target++;
          ta.setSelectionRange(target, target);
          return;
        }
      }
    }

    const indentToken = (editCtx.kind === "codeBlock" || editCtx.prefersTabIndent) ? "\t" : "  ";

    if (!isShift && selStart === selEnd) {
      // Check if cursor is on a list line -> indent line start cleanly
      const lineStart = val.lastIndexOf("\n", selStart - 1) + 1;
      const linePrefix = val.slice(lineStart, selStart);
      if (editCtx.kind === "list" && /^[ \t]*([-*+]|\d+[.)])\s/.test(val.slice(lineStart))) {
        insertTextAtCaret(ta, indentToken, lineStart, lineStart);
        const newPos = selStart + indentToken.length;
        ta.setSelectionRange(newPos, newPos);
        return;
      }
      if (editCtx.kind === "codeBlock" || editCtx.prefersTabIndent || linePrefix.includes("\t")) {
        insertTextAtCaret(ta, "\t");
      } else {
        insertTextAtCaret(ta, indentToken);
      }
      return;
    }

    // Shift+Tab: remove one leading tab or up to 2 spaces on current line
    if (isShift) {
      const lineStart = val.lastIndexOf("\n", selStart - 1) + 1;
      if (val[lineStart] === "\t") {
        insertTextAtCaret(ta, "", lineStart, lineStart + 1);
      } else if (val.slice(lineStart, lineStart + 2) === "  ") {
        insertTextAtCaret(ta, "", lineStart, lineStart + 2);
      } else if (val[lineStart] === " ") {
        insertTextAtCaret(ta, "", lineStart, lineStart + 1);
      }
    }
  }

  function handleFaithfulEnter(editCtx) {
    const ta = editCtx.textareaEl;
    const val = ta.value;
    const selStart = ta.selectionStart;
    const selEnd = ta.selectionEnd;
    if (selStart !== selEnd) return false;

    const lineStart = val.lastIndexOf("\n", selStart - 1) + 1;
    const currentLine = val.slice(lineStart, selStart);
    const leadingMatch = currentLine.match(/^([ \t]*)/);
    const leadingWS = leadingMatch ? leadingMatch[1] : "";

    // Inside fenced code block, table, HTML, or meta: ONLY copy verbatim leading whitespace (never convert \t!)
    if (
      editCtx.kind === "codeBlock" ||
      editCtx.kind === "table" ||
      editCtx.kind === "htmlBlock" ||
      editCtx.kind === "htmlGroup" ||
      editCtx.kind === "meta"
    ) {
      if (leadingWS.length > 0) {
        insertTextAtCaret(ta, "\n" + leadingWS);
        return true;
      }
      return false;
    }

    // Task list continuation: `- [ ] ` / `- [x] `
    const taskMatch = currentLine.match(/^([ \t]*)([-*+]|(\d+)([.)]))([ \t]+)\[[ xX]\]([ \t]+)(.*)$/);
    if (taskMatch) {
      const [, ws, marker, numStr, numDelim, sp1, sp2, rest] = taskMatch;
      if (rest.trim() === "") {
        // Empty task item -> clear marker to exit list cleanly
        insertTextAtCaret(ta, "", lineStart, selStart);
        return true;
      }
      const nextMarker = numStr ? `${Number(numStr) + 1}${numDelim}` : marker;
      insertTextAtCaret(ta, `\n${ws}${nextMarker}${sp1}[ ]${sp2}`);
      return true;
    }

    // Bullet / ordered list continuation
    const listMatch = currentLine.match(/^([ \t]*)([-*+]|(\d+)([.)]))([ \t]+)(.*)$/);
    if (listMatch) {
      const [, ws, marker, numStr, numDelim, sp, rest] = listMatch;
      if (rest.trim() === "") {
        insertTextAtCaret(ta, "", lineStart, selStart);
        return true;
      }
      const nextMarker = numStr ? `${Number(numStr) + 1}${numDelim}` : marker;
      insertTextAtCaret(ta, `\n${ws}${nextMarker}${sp}`);
      return true;
    }

    // Blockquote continuation
    const quoteMatch = currentLine.match(/^([ \t]*(?:>[ \t]*)+)(.*)$/);
    if (quoteMatch) {
      const [, prefix, rest] = quoteMatch;
      if (rest.trim() === "") {
        insertTextAtCaret(ta, "", lineStart, selStart);
        return true;
      }
      insertTextAtCaret(ta, "\n" + prefix);
      return true;
    }

    if (leadingWS.length > 0) {
      insertTextAtCaret(ta, "\n" + leadingWS);
      return true;
    }
    return false;
  }

  function handleTextareaPaste(e, editCtx) {
    const items = e.clipboardData && e.clipboardData.items;
    if (!items) return;
    for (const item of items) {
      if (item.type && item.type.startsWith("image/")) {
        const file = item.getAsFile();
        if (!file) continue;
        e.preventDefault();
        const reader = new FileReader();
        reader.onload = () => {
          const dataUrl = String(reader.result || "");
          const commaIdx = dataUrl.indexOf(",");
          if (commaIdx < 0) return;
          const base64 = dataUrl.slice(commaIdx + 1);
          const reqID = "paste-" + (++state.requestSeq);
          state.pendingPasteRequests.set(reqID, editCtx);
          postToSwift({
            type: "pasteImage",
            requestID: reqID,
            base64,
            mimeType: item.type
          });
        };
        reader.readAsDataURL(file);
        return;
      }
    }
  }

  window.vgResolvePasteImage = function (payload) {
    const editCtx = state.pendingPasteRequests.get(payload.requestID);
    state.pendingPasteRequests.delete(payload.requestID);
    if (!editCtx || state.activeEdit !== editCtx) return;
    if (payload.markdownPath) {
      insertTextAtCaret(editCtx.textareaEl, `![](${payload.markdownPath})`);
      scheduleDraftSync(editCtx);
    }
  };

  function commitActiveBlock(restoreViewportAnchor, autoSave = false) {
    const editCtx = state.activeEdit;
    if (!editCtx) return;
    if (editCtx.draftTimer) {
      clearTimeout(editCtx.draftTimer);
      editCtx.draftTimer = null;
    }

    const oldTop = editCtx.wrapperEl.getBoundingClientRect().top;
    const fallbackY = window.scrollY;
    const newText = editCtx.textareaEl.value;
    const changed = newText !== editCtx.initialText;
    const hadDraft = !!editCtx.hasSentDraft;

    // Clear activeEdit before removing DOM nodes so synchronous blur events cannot re-enter
    state.activeEdit = null;
    postToSwift({ type: "editingStateChanged", isEditing: false });
    editCtx.shellEl.remove();
    if (editCtx.contentEl) editCtx.contentEl.style.display = "";
    if (editCtx.triggerEl) editCtx.triggerEl.style.display = "";

    // Restore viewport anchor immediately after swapping <textarea> back to rendered block
    if (restoreViewportAnchor) {
      const newTop = editCtx.wrapperEl.getBoundingClientRect().top;
      if (Math.abs(newTop - oldTop) > 1) {
        window.scrollBy(0, newTop - oldTop);
      }
    }

    if (changed) {
      if (restoreViewportAnchor) {
        state.pendingScrollAnchor = {
          type: "block",
          blockIndex: editCtx.blockIndex,
          oldTop,
          fallbackY
        };
      }
      postToSwift({
        type: "commitBlock",
        filePath: editCtx.filePath,
        blockID: editCtx.blockID,
        startLine: editCtx.startLine,
        endLine: editCtx.endLine,
        text: newText,
        autoSave: !!autoSave
      });
    } else if (hadDraft) {
      postToSwift({
        type: "draftChanged",
        filePath: editCtx.filePath,
        startLine: editCtx.startLine,
        endLine: editCtx.endLine,
        text: editCtx.initialText
      });
    }
  }

  window.vgCommitActiveBlock = function () {
    commitActiveBlock(true, false);
  };

  window.vgFlushActiveBlock = function () {
    const editCtx = state.activeEdit;
    if (!editCtx) return null;
    if (editCtx.draftTimer) {
      clearTimeout(editCtx.draftTimer);
      editCtx.draftTimer = null;
    }

    const newText = editCtx.textareaEl.value;
    const changed = newText !== editCtx.initialText;
    const hadDraft = !!editCtx.hasSentDraft;

    state.activeEdit = null;
    postToSwift({ type: "editingStateChanged", isEditing: false });
    editCtx.shellEl.remove();
    if (editCtx.contentEl) editCtx.contentEl.style.display = "";
    if (editCtx.triggerEl) editCtx.triggerEl.style.display = "";

    return {
      filePath: editCtx.filePath || "",
      startLine: editCtx.startLine,
      endLine: editCtx.endLine,
      text: changed ? newText : editCtx.initialText,
      changed,
      hadDraft
    };
  };

  // ---- Selection Floating Toolbar (Multi-Block Delete / Edit in Source / Copy Source) ----
  let selectionToolbarEl = null;
  let currentSelectionBlocks = null;

  function ensureSelectionToolbar() {
    if (selectionToolbarEl) return selectionToolbarEl;
    const bar = document.createElement("div");
    bar.className = "vg-selection-toolbar";
    bar.setAttribute("role", "toolbar");
    bar.setAttribute("aria-label", "段落操作");
    bar.style.display = "none";

    const mkBtn = (className, title, svgMarkup, onClick) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "vg-selection-btn " + className;
      btn.title = title;
      btn.setAttribute("aria-label", title);
      btn.innerHTML = svgMarkup;
      btn.addEventListener("mousedown", (e) => {
        e.preventDefault();
        e.stopPropagation();
      });
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        e.stopPropagation();
        onClick();
      });
      return btn;
    };

    const trashSVG = `<svg viewBox="0 0 16 16" width="14" height="14" fill="currentColor" aria-hidden="true"><path d="M11 1.75V3h2.25a.75.75 0 0 1 0 1.5H2.75a.75.75 0 0 1 0-1.5H5V1.75C5 .784 5.784 0 6.75 0h2.5C10.216 0 11 .784 11 1.75ZM4.496 6.675l.66 6.6a.25.25 0 0 0 .249.225h5.19a.25.25 0 0 0 .249-.225l.66-6.6a.75.75 0 0 1 1.492.149l-.66 6.6A1.748 1.748 0 0 1 10.595 15h-5.19a1.75 1.75 0 0 1-1.741-1.575l-.66-6.6a.75.75 0 1 1 1.492-.15ZM6.5 1.75V3h3V1.75a.25.25 0 0 0-.25-.25h-2.5a.25.25 0 0 0-.25.25Z"/></svg>`;
    const codeSVG = `<svg viewBox="0 0 16 16" width="14" height="14" fill="currentColor" aria-hidden="true"><path d="m11.28 3.22 4.25 4.25a.75.75 0 0 1 0 1.06l-4.25 4.25a.749.749 0 0 1-1.275-.326.749.749 0 0 1 .215-.734L13.94 8l-3.72-3.72a.749.749 0 0 1 .326-1.275.749.749 0 0 1 .734.215Zm-6.56 0a.751.751 0 0 1 1.042.018.751.751 0 0 1 .018 1.042L2.06 8l3.72 3.72a.749.749 0 0 1-.326 1.275.749.749 0 0 1-.734-.215L.47 8.53a.75.75 0 0 1 0-1.06Z"/></svg>`;
    const copySVG = `<svg viewBox="0 0 16 16" width="14" height="14" fill="currentColor" aria-hidden="true"><path d="M0 6.75C0 5.784.784 5 1.75 5h1.5a.75.75 0 0 1 0 1.5h-1.5a.25.25 0 0 0-.25.25v7.5c0 .138.112.25.25.25h7.5a.25.25 0 0 0 .25-.25v-1.5a.75.75 0 0 1 1.5 0v1.5A1.75 1.75 0 0 1 9.25 16h-7.5A1.75 1.75 0 0 1 0 14.25Z"/><path d="M5 1.75C5 .784 5.784 0 6.75 0h7.5C15.216 0 16 .784 16 1.75v7.5A1.75 1.75 0 0 1 14.25 11h-7.5A1.75 1.75 0 0 1 5 9.25Zm1.75-.25a.25.25 0 0 0-.25.25v7.5c0 .138.112.25.25.25h7.5a.25.25 0 0 0 .25-.25v-7.5a.25.25 0 0 0-.25-.25Z"/></svg>`;

    const deleteBtn = mkBtn("vg-btn-delete", "删除选中段落 (Delete)", trashSVG, () => {
      if (!currentSelectionBlocks || !state.isEditable) return;
      const info = currentSelectionBlocks;
      triggerDeleteSelectedBlocks(info);
    });
    const sourceBtn = mkBtn("vg-btn-source", "在源码中编辑", codeSVG, () => {
      if (!currentSelectionBlocks) return;
      const info = currentSelectionBlocks;
      hideSelectionToolbar();
      postToSwift({
        type: "requestSourceMode",
        startLine: info.startLine,
        endLine: info.endLine
      });
    });
    const copyBtn = mkBtn("vg-btn-copy", "按整块复制 Markdown 源码", copySVG, () => {
      if (!currentSelectionBlocks) return;
      const info = currentSelectionBlocks;
      hideSelectionToolbar();
      postToSwift({
        type: "copyBlocks",
        startLine: info.startLine,
        endLine: info.endLine,
        blockCount: info.blockCount
      });
    });

    bar.appendChild(deleteBtn);
    bar.appendChild(sourceBtn);
    bar.appendChild(copyBtn);
    document.body.appendChild(bar);
    selectionToolbarEl = bar;
    return bar;
  }

  function computeSelectedBlocks() {
    if (state.activeEdit) return null;
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || sel.rangeCount === 0) return null;
    const range = sel.getRangeAt(0);
    if (!root.contains(range.commonAncestorContainer)) return null;

    const blocks = Array.from(root.children).filter((el) => el.classList.contains("vg-block"));
    let firstIdx = -1;
    let lastIdx = -1;
    for (let i = 0; i < blocks.length; i++) {
      const content = blocks[i].querySelector(":scope > .vg-block-content") || blocks[i];
      if (range.intersectsNode(content)) {
        if (firstIdx < 0) firstIdx = i;
        lastIdx = i;
      }
    }
    if (firstIdx < 0 || lastIdx < firstIdx) return null;

    const startLine = Number(blocks[firstIdx].dataset.startLine || "1");
    const endLine = Number(blocks[lastIdx].dataset.endLine || String(startLine));
    return {
      firstIdx,
      lastIdx,
      startLine,
      endLine,
      blockCount: lastIdx - firstIdx + 1,
      rect: range.getBoundingClientRect()
    };
  }

  function showSelectionToolbar(info, clientX, clientY) {
    const bar = ensureSelectionToolbar();
    currentSelectionBlocks = info;
    const deleteBtn = bar.querySelector(".vg-btn-delete");
    if (deleteBtn) {
      deleteBtn.style.display = state.isEditable ? "inline-flex" : "none";
    }
    bar.style.display = "inline-flex";

    const barRect = bar.getBoundingClientRect();
    const anchorX = (typeof clientX === "number" && clientX > 0)
      ? clientX
      : (info.rect.left + info.rect.width / 2);
    const anchorY = (typeof clientY === "number" && clientY > 0)
      ? clientY
      : info.rect.top;

    let left = anchorX - barRect.width / 2;
    let top = anchorY - barRect.height - 10;
    if (top < 8) {
      top = anchorY + 14;
    }
    left = Math.max(8, Math.min(window.innerWidth - barRect.width - 8, left));
    top = Math.max(8, Math.min(window.innerHeight - barRect.height - 8, top));

    bar.style.left = `${Math.round(left)}px`;
    bar.style.top = `${Math.round(top)}px`;
  }

  function hideSelectionToolbar() {
    currentSelectionBlocks = null;
    if (selectionToolbarEl) {
      selectionToolbarEl.style.display = "none";
    }
  }

  function triggerDeleteSelectedBlocks(info) {
    if (!state.isEditable || !info) return;
    state.pendingScrollAnchor = { type: "scrollY", y: window.scrollY };
    hideSelectionToolbar();
    const sel = window.getSelection();
    if (sel) sel.removeAllRanges();
    postToSwift({
      type: "deleteBlocks",
      filePath: state.filePath,
      startLine: info.startLine,
      endLine: info.endLine,
      blockCount: info.blockCount
    });
  }

  // ---- Image Right-Click Context Menu ("替换图片") ----
  let imageMenuEl = null;

  function ensureImageContextMenu() {
    if (imageMenuEl) return imageMenuEl;
    const menu = document.createElement("div");
    menu.className = "vg-image-context-menu";
    menu.setAttribute("role", "menu");
    menu.style.display = "none";
    document.body.appendChild(menu);
    imageMenuEl = menu;
    return menu;
  }

  function hideImageContextMenu() {
    if (imageMenuEl) {
      imageMenuEl.style.display = "none";
      imageMenuEl.innerHTML = "";
    }
  }

  function showImageContextMenu(clientX, clientY, payload) {
    const menu = ensureImageContextMenu();
    menu.innerHTML = "";

    const item = document.createElement("button");
    item.type = "button";
    item.className = "vg-context-menu-item";
    item.innerHTML = `<svg viewBox="0 0 16 16" width="14" height="14" fill="currentColor" aria-hidden="true"><path d="M16 13.25A1.75 1.75 0 0 1 14.25 15H1.75A1.75 1.75 0 0 1 0 13.25V2.75C0 1.784.784 1 1.75 1h12.5c.966 0 1.75.784 1.75 1.75ZM1.75 2.5a.25.25 0 0 0-.25.25v10.5c0 .138.112.25.25.25h.94l.03-.03 6.077-6.078a1.75 1.75 0 0 1 2.412-.06L14.5 10.31V2.75a.25.25 0 0 0-.25-.25Zm12.5 11a.25.25 0 0 0 .25-.25v-.917l-4.298-3.817a.25.25 0 0 0-.344.009L4.81 13.5ZM7 6a2 2 0 1 1-3.999.001A2 2 0 0 1 7 6ZM5.5 6a.5.5 0 1 0-1 0 .5.5 0 0 0 1 0Z"/></svg><span>替换图片</span>`;
    item.addEventListener("mousedown", (e) => e.stopPropagation());
    item.addEventListener("click", (e) => {
      e.preventDefault();
      e.stopPropagation();
      hideImageContextMenu();
      postToSwift({
        type: "replaceImage",
        filePath: state.filePath,
        startLine: payload.startLine,
        endLine: payload.endLine,
        rawSrc: payload.rawSrc,
        occurrenceIndex: payload.occurrenceIndex,
        blockImageIndex: payload.blockImageIndex
      });
    });

    menu.appendChild(item);
    menu.style.display = "block";
    const rect = menu.getBoundingClientRect();
    const left = Math.max(8, Math.min(window.innerWidth - rect.width - 8, clientX));
    const top = Math.max(8, Math.min(window.innerHeight - rect.height - 8, clientY));
    menu.style.left = `${Math.round(left)}px`;
    menu.style.top = `${Math.round(top)}px`;
  }

  // ---- Click Routing (Drag-Safe, Interactive Elements Safe) ----
  function extractClickHint(ev, fallbackLine) {
    let clickedLine = fallbackLine;
    const posNode = ev.target && ev.target.closest ? ev.target.closest("[data-sourcepos]") : null;
    if (posNode) {
      const sp = posNode.getAttribute("data-sourcepos") || "";
      const m = sp.match(/^(\d+):/);
      if (m) clickedLine = Number(m[1]);
    }

    let snippet = "";
    let snippetAnchorOffset = 0;
    if (document.caretRangeFromPoint) {
      const range = document.caretRangeFromPoint(ev.clientX, ev.clientY);
      if (range && range.startContainer && range.startContainer.nodeType === Node.TEXT_NODE) {
        const text = range.startContainer.textContent || "";
        const off = range.startOffset;
        const start = Math.max(0, off - 4);
        const end = Math.min(text.length, off + 6);
        snippet = text.slice(start, end);
        snippetAnchorOffset = off - start;
      }
    }
    return { clickedLine, snippet, snippetAnchorOffset };
  }

  root.addEventListener("mousedown", (ev) => {
    hideImageContextMenu();
    if (ev.button !== 0) return;
    hideSelectionToolbar();
    state.pointerDown = { x: ev.clientX, y: ev.clientY };
  });

  root.addEventListener("contextmenu", (ev) => {
    if (state.activeEdit || !state.isEditable) return;
    const img = ev.target && ev.target.closest ? ev.target.closest("img") : null;
    if (!img) return;
    const wrapper = img.closest(".vg-block");
    if (!wrapper) return;
    ev.preventDefault();
    hideSelectionToolbar();

    const startLine = Number(wrapper.dataset.startLine || "1");
    const endLine = Number(wrapper.dataset.endLine || String(startLine));
    const rawSrc = img.getAttribute("data-vg-raw-src") || "";
    const allImgs = Array.from(wrapper.querySelectorAll(".vg-block-content img"));
    const blockImageIndex = Math.max(0, allImgs.indexOf(img));
    const sameSrcImgs = allImgs.filter((el) => (el.getAttribute("data-vg-raw-src") || "") === rawSrc);
    const occurrenceIndex = Math.max(0, sameSrcImgs.indexOf(img));

    showImageContextMenu(ev.clientX, ev.clientY, {
      startLine,
      endLine,
      rawSrc,
      occurrenceIndex,
      blockImageIndex
    });
  });

  root.addEventListener("mouseup", (ev) => {
    if (ev.button !== 0 || !state.pointerDown) return;
    const dx = Math.abs(ev.clientX - state.pointerDown.x);
    const dy = Math.abs(ev.clientY - state.pointerDown.y);
    state.pointerDown = null;

    // Ignore drag-selections completely (zero flicker!), and show selection floating toolbar
    if (dx >= 4 || dy >= 4) {
      if (state.activeEdit && state.activeEdit.pendingBlurCommit) {
        commitActiveBlock(true, false);
      }
      if (!state.activeEdit) {
        const info = computeSelectedBlocks();
        if (info) showSelectionToolbar(info, ev.clientX, ev.clientY);
      }
      return;
    }
    const sel = window.getSelection();
    if (sel && !sel.isCollapsed) {
      if (state.activeEdit && state.activeEdit.pendingBlurCommit) {
        commitActiveBlock(true, false);
      }
      if (!state.activeEdit) {
        const info = computeSelectedBlocks();
        if (info) showSelectionToolbar(info, ev.clientX, ev.clientY);
      }
      return;
    }

    // Ignore clicks inside active editor shell
    if (ev.target.closest && ev.target.closest(".vg-editor-shell")) return;

    // Capture click target before committing active editor to avoid pre-shift hit-testing errors
    const checkbox = ev.target.closest && ev.target.closest("input.task-list-item-checkbox");
    const interactive = ev.target.closest && ev.target.closest("a, summary, img, .vg-edit-trigger");
    const wrapper = ev.target.closest && ev.target.closest(".vg-block");
    const blockIndex = wrapper ? Number(wrapper.dataset.blockIndex) : -1;
    const startLine = wrapper ? Number(wrapper.dataset.startLine || "1") : 1;
    const hint = (!checkbox && !interactive && state.isEditable && wrapper)
      ? extractClickHint(ev, startLine)
      : null;

    const prevWrapper = state.activeEdit ? state.activeEdit.wrapperEl : null;
    if (state.activeEdit && (!wrapper || wrapper !== prevWrapper || state.activeEdit.pendingBlurCommit)) {
      commitActiveBlock(true, false);
    }

    // Check task checkbox toggle
    if (checkbox) {
      return; // handled by `change` event below
    }

    // Check interactive elements that must NOT trigger raw source editing
    if (interactive) {
      return;
    }

    if (!state.isEditable || !wrapper || wrapper === prevWrapper) return;
    requestOpenBlockEdit(blockIndex, hint, null);
  });

  window.addEventListener("scroll", () => {
    hideSelectionToolbar();
    hideImageContextMenu();
  }, { passive: true });

  document.addEventListener("selectionchange", () => {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed) {
      hideSelectionToolbar();
    }
  });

  document.addEventListener("mousedown", (ev) => {
    if (imageMenuEl && !imageMenuEl.contains(ev.target)) {
      hideImageContextMenu();
    }
  });

  window.addEventListener("mouseup", () => {
    if (state.pointerDown) {
      state.pointerDown = null;
      if (state.activeEdit && state.activeEdit.pendingBlurCommit) {
        commitActiveBlock(true, false);
      }
    }
  });

  window.addEventListener("blur", () => {
    state.pointerDown = null;
    hideSelectionToolbar();
    hideImageContextMenu();
    if (state.activeEdit) {
      commitActiveBlock(true, false);
    } else {
      postToSwift({ type: "editorBlurred", filePath: state.filePath });
    }
  });

  // Task checkbox click -> byte-faithful toggle on exact source line
  root.addEventListener("change", (ev) => {
    const target = ev.target;
    if (!target || !target.classList || !target.classList.contains("task-list-item-checkbox")) return;
    if (!state.isEditable) {
      ev.preventDefault();
      return;
    }
    const li = target.closest("[data-sourcepos]");
    const wrapper = target.closest(".vg-block");
    let line = wrapper ? Number(wrapper.dataset.startLine || "0") : 0;
    if (li) {
      const m = (li.getAttribute("data-sourcepos") || "").match(/^(\d+):/);
      if (m) line = Number(m[1]);
    }
    if (line > 0) {
      postToSwift({ type: "toggleTask", filePath: state.filePath, line });
    }
  });

  // Link routing: #anchor, relative repo files, external http(s)/mailto
  root.addEventListener("click", (ev) => {
    const link = ev.target.closest && ev.target.closest("a[href]");
    if (!link) return;
    const href = (link.getAttribute("href") || "").trim();
    if (!href) return;
    ev.preventDefault();

    if (href.startsWith("#")) {
      const targetId = decodeURIComponent(href.slice(1));
      window.vgScrollToAnchor({ anchorID: targetId });
      return;
    }

    if (/^(https?:|mailto:)/i.test(href)) {
      postToSwift({ type: "openExternalLink", url: href });
      return;
    }

    const resolved = resolveRepoRelativePath(href);
    if (resolved) {
      const hashIdx = resolved.suffix.indexOf("#");
      const anchor = hashIdx >= 0 ? decodeURIComponent(resolved.suffix.slice(hashIdx + 1)) : null;
      postToSwift({
        type: "openRepoLink",
        relativePath: resolved.relPath,
        anchor
      });
    }
  });

  // Global document-level keyboard shortcuts when previewing (no active textarea)
  document.addEventListener("keydown", (e) => {
    if (state.activeEdit) return;
    if ((e.metaKey || e.ctrlKey) && !e.shiftKey && e.key.toLowerCase() === "s") {
      e.preventDefault();
      postToSwift({ type: "requestSave" });
    } else if ((e.metaKey || e.ctrlKey) && !e.shiftKey && e.key.toLowerCase() === "f") {
      e.preventDefault();
      postToSwift({ type: "requestFind" });
    } else if (e.metaKey && e.key.toLowerCase() === "z") {
      e.preventDefault();
      state.pendingScrollAnchor = { type: "scrollY", y: window.scrollY };
      postToSwift({ type: e.shiftKey ? "requestDocRedo" : "requestDocUndo" });
    } else if (e.key === "Escape") {
      hideSelectionToolbar();
      hideImageContextMenu();
      const sel = window.getSelection();
      if (sel && !sel.isCollapsed) {
        sel.removeAllRanges();
      }
    } else if (
      (e.key === "Backspace" || e.key === "Delete") &&
      !e.metaKey && !e.ctrlKey && !e.altKey &&
      state.isEditable
    ) {
      const info = computeSelectedBlocks();
      // Safety guard: keyboard Delete/Backspace triggers block deletion ONLY when >= 2 blocks are selected
      if (info && info.blockCount >= 2) {
        e.preventDefault();
        triggerDeleteSelectedBlocks(info);
      }
    }
  });

  // ---- In-File Find Highlighting (Integrated with GitWish InFileFindBarView) ----
  function clearFindHighlights() {
    const marks = root.querySelectorAll("mark.vg-find-hit");
    for (const mark of marks) {
      const parent = mark.parentNode;
      if (!parent) continue;
      parent.replaceChild(document.createTextNode(mark.textContent || ""), mark);
      parent.normalize();
    }
  }

  function buildFindRegex(q) {
    if (!q || !q.query) return null;
    try {
      let pattern = q.isRegex
        ? q.query
        : q.query.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      if (q.wholeWord) {
        pattern = `\\b(?:${pattern})\\b`;
      }
      return new RegExp(pattern, q.caseSensitive ? "g" : "gi");
    } catch (_) {
      return null;
    }
  }

  function applyFindHighlights(q) {
    clearFindHighlights();
    state.findQuery = q;
    const regex = buildFindRegex(q);
    if (!regex) {
      postToSwift({ type: "findMatches", total: 0, activeIndex: 0 });
      return;
    }

    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        if (!node.nodeValue || !node.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
        const p = node.parentElement;
        if (!p || p.closest(".vg-editor-shell, .vg-edit-trigger")) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      }
    });

    const textNodes = [];
    while (walker.nextNode()) {
      textNodes.push(walker.currentNode);
    }

    const allMarks = [];
    for (const textNode of textNodes) {
      const text = textNode.nodeValue;
      regex.lastIndex = 0;
      let match;
      let lastIdx = 0;
      let frag = null;

      while ((match = regex.exec(text)) !== null) {
        if (match[0].length === 0) {
          regex.lastIndex++;
          continue;
        }
        if (!frag) frag = document.createDocumentFragment();
        if (match.index > lastIdx) {
          frag.appendChild(document.createTextNode(text.slice(lastIdx, match.index)));
        }
        const mark = document.createElement("mark");
        mark.className = "vg-find-hit";
        mark.textContent = match[0];
        frag.appendChild(mark);
        allMarks.push(mark);
        lastIdx = match.index + match[0].length;
      }

      if (frag) {
        if (lastIdx < text.length) {
          frag.appendChild(document.createTextNode(text.slice(lastIdx)));
        }
        textNode.parentNode.replaceChild(frag, textNode);
      }
    }

    const total = allMarks.length;
    const activeIndex = total > 0 ? ((q.activeIndex % total) + total) % total : 0;
    if (total > 0) {
      const activeEl = allMarks[activeIndex];
      activeEl.classList.add("vg-find-active");
      activeEl.scrollIntoView({ behavior: "smooth", block: "center" });
    }
    postToSwift({ type: "findMatches", total, activeIndex });
  }

  window.vgApplyFind = function (payload) {
    applyFindHighlights(payload);
  };

  // Signal readiness to Swift host
  postToSwift({ type: "ready" });
})();
