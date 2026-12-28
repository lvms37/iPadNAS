const state = {
  view: "drive", // "drive" | "trash" | "search"
  path: "",
  viewMode: "grid", // "grid" | "list"
  items: [],
  trashItems: []
};

const el = (id) => document.getElementById(id);

function showToast(message, duration = 2600) {
  const toast = el("toast");
  toast.textContent = message;
  toast.classList.remove("hidden");
  clearTimeout(showToast._timer);
  showToast._timer = setTimeout(() => toast.classList.add("hidden"), duration);
}

function formatBytes(bytes) {
  if (!bytes || bytes <= 0) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB"];
  const i = Math.min(Math.floor(Math.log(bytes) / Math.log(1024)), units.length - 1);
  return `${(bytes / Math.pow(1024, i)).toFixed(i === 0 ? 0 : 1)} ${units[i]}`;
}

function iconFor(item) {
  if (item.isDirectory) return "📁";
  switch (item.category) {
    case "image": return "🖼️";
    case "video": return "🎬";
    case "audio": return "🎵";
    case "pdf": return "📕";
    case "text": return "📄";
    default: return "📦";
  }
}

async function api(url, options = {}) {
  const res = await fetch(url, { credentials: "same-origin", ...options });
  if (res.status === 401) {
    showLogin();
    throw new Error("로그인이 필요합니다.");
  }
  const contentType = res.headers.get("content-type") || "";
  const data = contentType.includes("application/json") ? await res.json() : await res.text();
  if (!res.ok) {
    throw new Error(data.error || `요청 실패 (${res.status})`);
  }
  return data;
}

function showLogin(errorMsg = "") {
  el("login-view").classList.remove("hidden");
  el("app-view").classList.add("hidden");
  el("login-error").textContent = errorMsg;
}

function showApp() {
  el("login-view").classList.add("hidden");
  el("app-view").classList.remove("hidden");
}

async function boot() {
  try {
    const me = await fetch("/api/auth/me", { credentials: "same-origin" }).then((r) => r.json());
    if (!me.passwordConfigured) {
      showLogin("먼저 아이패드의 iPadNAS 앱에서 관리자 비밀번호를 설정해 주세요.");
      return;
    }
    if (!me.authenticated) {
      showLogin();
      return;
    }
    showApp();
    await Promise.all([loadFolder(""), loadStorage()]);
  } catch (err) {
    showLogin("서버 연결을 확인해 주세요.");
  }
}

async function loadStorage() {
  try {
    const s = await api("/api/status");
    const total = s.totalBytes || 1;
    const used = s.usedByDeviceBytes || 0;
    const pct = Math.min(100, Math.round((used / total) * 100));
    el("storage-percent").textContent = `${pct}%`;
    el("storage-bar").style.width = `${pct}%`;
    el("storage-detail").textContent = `NAS ${formatBytes(s.usedByNASBytes)} · 여유 ${formatBytes(s.availableBytes)} / ${formatBytes(s.totalBytes)}`;
  } catch (_) {}
}

async function loadFolder(path) {
  state.view = "drive";
  state.path = path;
  updateNavActive("drive");
  el("trash-actions").classList.add("hidden");
  const data = await api(`/api/files?path=${encodeURIComponent(path)}`);
  state.path = data.path;
  state.items = data.items || [];
  renderBreadcrumbs();
  renderFiles(state.items);
}

async function loadTrash() {
  state.view = "trash";
  updateNavActive("trash");
  el("trash-actions").classList.remove("hidden");
  el("breadcrumbs").innerHTML = `<span class="crumb current">휴지통</span>`;
  const data = await api("/api/trash");
  state.trashItems = data.items || [];
  renderTrash(state.trashItems);
}

async function runSearch(query) {
  const q = query.trim();
  if (!q) {
    await loadFolder(state.path);
    return;
  }
  state.view = "search";
  el("trash-actions").classList.add("hidden");
  el("breadcrumbs").innerHTML = `<span class="crumb current">검색 결과: "${q}"</span>`;
  const data = await api(`/api/search?q=${encodeURIComponent(q)}`);
  state.items = data.items || [];
  renderFiles(state.items);
}

function updateNavActive(viewName) {
  document.querySelectorAll(".nav-item").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.view === viewName);
  });
}

function renderBreadcrumbs() {
  const container = el("breadcrumbs");
  container.innerHTML = "";
  const rootCrumb = document.createElement("span");
  rootCrumb.className = "crumb" + (state.path === "" ? " current" : "");
  rootCrumb.textContent = "내 드라이브";
  rootCrumb.onclick = () => loadFolder("");
  container.appendChild(rootCrumb);

  if (!state.path) return;
  const parts = state.path.split("/").filter(Boolean);
  let acc = "";
  parts.forEach((part, idx) => {
    const sep = document.createElement("span");
    sep.textContent = "/";
    sep.style.color = "var(--muted)";
    container.appendChild(sep);

    acc = acc ? `${acc}/${part}` : part;
    const target = acc;
    const crumb = document.createElement("span");
    crumb.className = "crumb" + (idx === parts.length - 1 ? " current" : "");
    crumb.textContent = part;
    if (idx < parts.length - 1) {
      crumb.onclick = () => loadFolder(target);
    }
    container.appendChild(crumb);
  });
}

function renderFiles(items) {
  const container = el("file-container");
  container.className = state.viewMode === "grid" ? "file-grid" : "file-list";
  container.innerHTML = "";

  if (!items.length) {
    el("empty-state").classList.remove("hidden");
    return;
  }
  el("empty-state").classList.add("hidden");

  for (const item of items) {
    const card = document.createElement("div");
    card.className = "file-card";

    const thumb = document.createElement("div");
    thumb.className = "file-thumb";
    if (!item.isDirectory && item.category === "image") {
      const img = document.createElement("img");
      img.src = `/api/file?path=${encodeURIComponent(item.path)}`;
      img.loading = "lazy";
      img.alt = item.name;
      thumb.appendChild(img);
    } else {
      thumb.textContent = iconFor(item);
    }

    const info = document.createElement("div");
    info.className = "file-info";
    const nameEl = document.createElement("div");
    nameEl.className = "file-name";
    nameEl.textContent = item.name;
    const metaEl = document.createElement("div");
    metaEl.className = "file-meta";
    metaEl.textContent = item.isDirectory
      ? "폴더"
      : `${formatBytes(item.size)} · ${item.modifiedAt.slice(0, 10)}`;
    info.append(nameEl, metaEl);

    const actions = document.createElement("div");
    actions.className = "file-actions";

    const renameBtn = document.createElement("button");
    renameBtn.className = "btn sm";
    renameBtn.textContent = "이름변경";
    renameBtn.onclick = async (e) => {
      e.stopPropagation();
      const newName = prompt("새 이름 입력:", item.name);
      if (!newName || newName === item.name) return;
      try {
        await api("/api/file/rename", {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ path: item.path, newName })
        });
        showToast("이름이 변경되었습니다.");
        await loadFolder(state.path);
      } catch (err) {
        showToast(err.message);
      }
    };

    const deleteBtn = document.createElement("button");
    deleteBtn.className = "btn sm danger";
    deleteBtn.textContent = "삭제";
    deleteBtn.onclick = async (e) => {
      e.stopPropagation();
      if (!confirm(`"${item.name}"을(를) 휴지통으로 이동할까요?`)) return;
      try {
        await api(`/api/file?path=${encodeURIComponent(item.path)}`, { method: "DELETE" });
        showToast("휴지통으로 이동했습니다.");
        await Promise.all([loadFolder(state.path), loadStorage()]);
      } catch (err) {
        showToast(err.message);
      }
    };

    actions.append(renameBtn, deleteBtn);
    if (!item.isDirectory) {
      const dlLink = document.createElement("a");
      dlLink.className = "btn sm";
      dlLink.textContent = "다운";
      dlLink.href = `/api/file?path=${encodeURIComponent(item.path)}&download=1`;
      dlLink.onclick = (e) => e.stopPropagation();
      actions.prepend(dlLink);
    }

    card.append(thumb, info, actions);
    card.onclick = () => {
      if (item.isDirectory) loadFolder(item.path);
      else openPreview(item);
    };
    container.appendChild(card);
  }
}

function renderTrash(items) {
  const container = el("file-container");
  container.className = "file-list";
  container.innerHTML = "";

  if (!items.length) {
    el("empty-state").classList.remove("hidden");
    return;
  }
  el("empty-state").classList.add("hidden");

  for (const item of items) {
    const card = document.createElement("div");
    card.className = "file-card";

    const thumb = document.createElement("div");
    thumb.className = "file-thumb";
    thumb.textContent = item.isDirectory ? "📁" : "🗑️";

    const info = document.createElement("div");
    info.className = "file-info";
    const nameEl = document.createElement("div");
    nameEl.className = "file-name";
    nameEl.textContent = item.name;
    const metaEl = document.createElement("div");
    metaEl.className = "file-meta";
    metaEl.textContent = `원래 위치: /${item.originalPath} · ${formatBytes(item.size)}`;
    info.append(nameEl, metaEl);

    const actions = document.createElement("div");
    actions.className = "file-actions";

    const restoreBtn = document.createElement("button");
    restoreBtn.className = "btn sm primary";
    restoreBtn.textContent = "복원";
    restoreBtn.onclick = async () => {
      try {
        await api("/api/trash/restore", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ id: item.id })
        });
        showToast("복원되었습니다.");
        await Promise.all([loadTrash(), loadStorage()]);
      } catch (err) {
        showToast(err.message);
      }
    };

    const permDelBtn = document.createElement("button");
    permDelBtn.className = "btn sm danger";
    permDelBtn.textContent = "영구 삭제";
    permDelBtn.onclick = async () => {
      if (!confirm(`"${item.name}"을(를) 영구 삭제할까요? 복구할 수 없습니다.`)) return;
      try {
        await api(`/api/trash?id=${encodeURIComponent(item.id)}`, { method: "DELETE" });
        showToast("영구 삭제했습니다.");
        await Promise.all([loadTrash(), loadStorage()]);
      } catch (err) {
        showToast(err.message);
      }
    };

    actions.append(restoreBtn, permDelBtn);
    card.append(thumb, info, actions);
    container.appendChild(card);
  }
}

async function openPreview(item) {
  const modal = el("preview-modal");
  const body = el("preview-body");
  el("preview-title").textContent = item.name;
  const fileUrl = `/api/file?path=${encodeURIComponent(item.path)}`;
  el("preview-download").href = `${fileUrl}&download=1`;
  body.innerHTML = "";

  if (item.category === "image") {
    const img = document.createElement("img");
    img.src = fileUrl;
    body.appendChild(img);
  } else if (item.category === "video") {
    const video = document.createElement("video");
    video.src = fileUrl;
    video.controls = true;
    video.autoplay = false;
    body.appendChild(video);
  } else if (item.category === "audio") {
    const audio = document.createElement("audio");
    audio.src = fileUrl;
    audio.controls = true;
    audio.style.width = "100%";
    body.appendChild(audio);
  } else if (item.category === "pdf") {
    const iframe = document.createElement("iframe");
    iframe.src = fileUrl;
    body.appendChild(iframe);
  } else if (item.category === "text") {
    const pre = document.createElement("pre");
    pre.textContent = "불러오는 중...";
    body.appendChild(pre);
    try {
      const text = await fetch(fileUrl, { credentials: "same-origin" }).then((r) => r.text());
      pre.textContent = text;
    } catch (_) {
      pre.textContent = "텍스트를 불러올 수 없습니다.";
    }
  } else {
    const info = document.createElement("div");
    info.style.textAlign = "center";
    info.innerHTML = `<p>이 파일 형식은 브라우저 미리보기를 지원하지 않습니다.</p><p class="file-meta">${formatBytes(item.size)}</p>`;
    body.appendChild(info);
  }

  modal.classList.remove("hidden");
}

function closePreview() {
  el("preview-modal").classList.add("hidden");
  el("preview-body").innerHTML = "";
}

async function uploadFiles(fileList) {
  const files = Array.from(fileList || []);
  if (!files.length) return;
  for (let i = 0; i < files.length; i++) {
    const file = files[i];
    showToast(`업로드 중 (${i + 1}/${files.length}): ${file.name}`, 10000);
    try {
      const url = `/api/upload?path=${encodeURIComponent(state.path)}&filename=${encodeURIComponent(file.name)}`;
      await api(url, {
        method: "POST",
        headers: { "Content-Type": "application/octet-stream" },
        body: file
      });
    } catch (err) {
      showToast(`실패: ${file.name} (${err.message})`);
      return;
    }
  }
  showToast(`${files.length}개 파일 업로드 완료`);
  await Promise.all([loadFolder(state.path), loadStorage()]);
}

// Event Bindings
el("login-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  el("login-error").textContent = "";
  const password = el("login-password").value;
  try {
    const res = await fetch("/api/auth/login", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      credentials: "same-origin",
      body: JSON.stringify({ password })
    });
    const data = await res.json();
    if (!res.ok) {
      el("login-error").textContent = data.error || "로그인 실패";
      return;
    }
    el("login-password").value = "";
    showApp();
    await Promise.all([loadFolder(""), loadStorage()]);
  } catch (_) {
    el("login-error").textContent = "서버와 통신할 수 없습니다.";
  }
});

el("btn-logout").addEventListener("click", async () => {
  await fetch("/api/auth/logout", { method: "POST", credentials: "same-origin" });
  showLogin();
});

document.querySelectorAll(".nav-item").forEach((btn) => {
  btn.addEventListener("click", () => {
    if (btn.dataset.view === "drive") loadFolder("");
    if (btn.dataset.view === "trash") loadTrash();
  });
});

el("btn-new-folder").addEventListener("click", async () => {
  const name = prompt("새 폴더 이름:");
  if (!name) return;
  try {
    await api("/api/folders", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ path: state.path, name })
    });
    showToast("폴더를 만들었습니다.");
    await loadFolder(state.path);
  } catch (err) {
    showToast(err.message);
  }
});

const triggerUpload = () => el("file-input").click();
el("btn-upload-side").addEventListener("click", triggerUpload);
el("btn-upload-top").addEventListener("click", triggerUpload);
el("file-input").addEventListener("change", (e) => {
  uploadFiles(e.target.files);
  e.target.value = "";
});

el("btn-view-toggle").addEventListener("click", () => {
  state.viewMode = state.viewMode === "grid" ? "list" : "grid";
  el("btn-view-toggle").textContent = state.viewMode === "grid" ? "리스트" : "그리드";
  if (state.view === "drive" || state.view === "search") renderFiles(state.items);
});

el("btn-empty-trash").addEventListener("click", async () => {
  if (!confirm("휴지통의 모든 항목을 영구 삭제할까요?")) return;
  await api("/api/trash/empty", { method: "POST" });
  showToast("휴지통을 비웠습니다.");
  await Promise.all([loadTrash(), loadStorage()]);
});

let searchTimer;
el("search-input").addEventListener("input", (e) => {
  clearTimeout(searchTimer);
  searchTimer = setTimeout(() => runSearch(e.target.value), 250);
});

const dropZone = el("drop-zone");
dropZone.addEventListener("dragover", (e) => {
  e.preventDefault();
  if (state.view === "drive") dropZone.classList.add("dragover");
});
dropZone.addEventListener("dragleave", () => dropZone.classList.remove("dragover"));
dropZone.addEventListener("drop", (e) => {
  e.preventDefault();
  dropZone.classList.remove("dragover");
  if (state.view === "drive") uploadFiles(e.dataTransfer.files);
});

el("preview-close").addEventListener("click", closePreview);
document.querySelector(".modal-backdrop").addEventListener("click", closePreview);

boot();
