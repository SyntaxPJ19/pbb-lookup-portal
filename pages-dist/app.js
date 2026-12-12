(() => {
  "use strict";

  const UNAVAILABLE_FALLBACK =
    "This PBB Lookup Portal is no longer available. Please contact the Personnel Section for assistance.";

  const unavailableSection = document.getElementById("unavailable-section");
  const unavailableMessage = document.getElementById("unavailable-message");
  const pinSection = document.getElementById("pin-section");
  const searchSection = document.getElementById("search-section");

  const pinForm = document.getElementById("pin-form");
  const pinInput = document.getElementById("pin-input");
  const pinError = document.getElementById("pin-error");
  const pinSubmit = document.getElementById("pin-submit");

  const searchForm = document.getElementById("search-form");
  const searchInput = document.getElementById("search-input");
  const suggestionsList = document.getElementById("suggestions-list");
  const clearBtn = document.getElementById("clear-btn");
  const logoutBtn = document.getElementById("logout-btn");
  const searchStatus = document.getElementById("search-status");

  const resultCard = document.getElementById("result-card");
  const confettiLayer = document.getElementById("confetti-layer");
  const empNameEl = document.getElementById("emp-name");
  const empSchoolEl = document.getElementById("emp-school");
  const empSgEl = document.getElementById("emp-sg");
  const empStepEl = document.getElementById("emp-step");
  const empSalaryEl = document.getElementById("emp-salary");
  const empPbbEl = document.getElementById("emp-pbb");

  let debounceTimer = null;
  let activeIndex = -1;
  let currentSuggestions = [];
  let selectedEmployeeId = null;
  let searchAbortController = null;

  function showScreen(screen) {
    unavailableSection.classList.toggle("hidden", screen !== "unavailable");
    pinSection.classList.toggle("hidden", screen !== "pin");
    searchSection.classList.toggle("hidden", screen !== "search");
  }

  function showUnavailable(message) {
    unavailableMessage.textContent = message || UNAVAILABLE_FALLBACK;
    clearSearchState();
    showScreen("unavailable");
  }

  function formatPeso(value) {
    if (!value || value === "Not Available") return "Not Available";
    const str = String(value).trim();
    return str.startsWith("₱") ? str : `₱${str}`;
  }

  function hideSuggestions() {
    suggestionsList.innerHTML = "";
    suggestionsList.classList.add("hidden");
    searchInput.setAttribute("aria-expanded", "false");
    activeIndex = -1;
    currentSuggestions = [];
  }

  function hideResult() {
    resultCard.classList.add("hidden");
    if (confettiLayer) {
      confettiLayer.innerHTML = "";
    }
    empNameEl.textContent = "";
    empSchoolEl.textContent = "";
    empSgEl.textContent = "";
    empStepEl.textContent = "";
    empSalaryEl.textContent = "";
    empPbbEl.textContent = "";
  }

  function triggerPinShake() {
    pinInput.classList.remove("shake-error");
    void pinInput.offsetWidth;
    pinInput.classList.add("shake-error");
  }

  function appendHighlightedText(container, text, query) {
    const rawQuery = String(query || "").trim();
    const tokens = rawQuery
      .split(/\s+/)
      .map((t) => t.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"))
      .filter((t) => t.length >= 2);

    if (!tokens.length) {
      container.textContent = text;
      return;
    }

    const regex = new RegExp(`(${tokens.join("|")})`, "gi");
    const parts = String(text).split(regex);
    parts.forEach((part, idx) => {
      if (!part) return;
      if (idx % 2 === 1) {
        const mark = document.createElement("mark");
        mark.className = "match-highlight";
        mark.textContent = part;
        container.appendChild(mark);
      } else {
        container.appendChild(document.createTextNode(part));
      }
    });
  }

  function triggerCelebrationConfetti() {
    if (!confettiLayer) return;
    if (window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
      return;
    }
    confettiLayer.innerHTML = "";
    const colors = ["#7ed9b4", "#8ac7f7", "#a8e6cf", "#b6dcfb", "#5ec49e", "#6eb5e8"];
    const pieceCount = 18;
    const frag = document.createDocumentFragment();
    for (let i = 0; i < pieceCount; i += 1) {
      const piece = document.createElement("span");
      piece.className = "confetti-piece";
      piece.style.left = `${5 + ((i * 5.2) % 90)}%`;
      piece.style.backgroundColor = colors[i % colors.length];
      piece.style.animationDelay = `${(i % 6) * 0.08}s`;
      frag.appendChild(piece);
    }
    confettiLayer.appendChild(frag);
  }

  function clearSearchState() {
    if (debounceTimer) {
      clearTimeout(debounceTimer);
      debounceTimer = null;
    }
    if (searchAbortController) {
      searchAbortController.abort();
      searchAbortController = null;
    }
    selectedEmployeeId = null;
    searchInput.value = "";
    searchStatus.textContent = "";
    hideSuggestions();
    hideResult();
  }

  async function apiFetch(url, options = {}) {
    const res = await fetch(url, {
      credentials: "same-origin",
      headers: {
        "Content-Type": "application/json",
        ...(options.headers || {}),
      },
      ...options,
    });

    let data = {};
    try {
      data = await res.json();
    } catch {
      data = {};
    }

    if (res.status === 410 || data.unavailable) {
      showUnavailable(data.error);
      throw new Error("PORTAL_UNAVAILABLE");
    }

    if (res.status === 401 && !url.endsWith("/api/auth/verify")) {
      clearSearchState();
      pinInput.value = "";
      pinError.textContent = data.error || "Your session has expired. Please enter the PIN again.";
      showScreen("pin");
      pinInput.focus();
      throw new Error("UNAUTHORIZED");
    }

    return { res, data };
  }

  async function checkInitialStatus() {
    try {
      const { res, data } = await apiFetch("/api/status", { method: "GET" });
      if (!res.ok) {
        showScreen("pin");
        return;
      }
      if (data.authenticated) {
        showScreen("search");
        searchInput.focus();
      } else {
        showScreen("pin");
        pinInput.focus();
      }
    } catch (err) {
      if (err.message !== "PORTAL_UNAVAILABLE") {
        showScreen("pin");
      }
    }
  }

  pinInput.addEventListener("input", () => {
    const digitsOnly = pinInput.value.replace(/\D/g, "").slice(0, 6);
    if (pinInput.value !== digitsOnly) {
      pinInput.value = digitsOnly;
    }
    if (pinError.textContent) {
      pinError.textContent = "";
    }
  });

  pinForm.addEventListener("submit", async (e) => {
    e.preventDefault();
    const pin = pinInput.value.trim();

    if (!/^\d{6}$/.test(pin)) {
      pinError.textContent = "Please enter exactly 6 numeric digits.";
      triggerPinShake();
      pinInput.focus();
      return;
    }

    pinSubmit.disabled = true;
    pinError.textContent = "";

    try {
      const { res, data } = await apiFetch("/api/auth/verify", {
        method: "POST",
        body: JSON.stringify({ pin }),
      });

      if (!res.ok || !data.ok) {
        pinError.textContent = data.error || "Incorrect PIN. Please try again.";
        triggerPinShake();
        pinInput.value = "";
        pinInput.focus();
        return;
      }

      pinInput.value = "";
      clearSearchState();
      showScreen("search");
      searchInput.focus();
    } catch (err) {
      if (err.message !== "PORTAL_UNAVAILABLE") {
        pinError.textContent = "Unable to verify PIN right now. Please try again.";
      }
    } finally {
      pinSubmit.disabled = false;
    }
  });

  logoutBtn.addEventListener("click", async () => {
    try {
      await fetch("/api/auth/logout", {
        method: "POST",
        credentials: "same-origin",
      });
    } catch {
      // Proceed to clear local UI state even if network fails
    }
    clearSearchState();
    pinInput.value = "";
    pinError.textContent = "";
    showScreen("pin");
    pinInput.focus();
  });

  clearBtn.addEventListener("click", () => {
    clearSearchState();
    searchInput.focus();
  });

  function renderSuggestions(items) {
    suggestionsList.innerHTML = "";
    currentSuggestions = items;
    activeIndex = -1;

    if (!items.length) {
      hideSuggestions();
      return;
    }

    const frag = document.createDocumentFragment();
    items.forEach((item, index) => {
      const li = document.createElement("li");
      li.className = "suggestion-item";
      li.setAttribute("role", "option");
      li.setAttribute("id", `suggestion-${index}`);
      li.setAttribute("aria-selected", "false");

      const nameSpan = document.createElement("span");
      nameSpan.className = "suggestion-name";
      appendHighlightedText(nameSpan, item.name, searchInput.value);

      const schoolSpan = document.createElement("span");
      schoolSpan.className = "suggestion-school";
      schoolSpan.textContent = item.school;

      li.appendChild(nameSpan);
      li.appendChild(schoolSpan);

      li.addEventListener("mousedown", (ev) => {
        ev.preventDefault();
        selectEmployee(item);
      });

      frag.appendChild(li);
    });

    suggestionsList.appendChild(frag);
    suggestionsList.classList.remove("hidden");
    searchInput.setAttribute("aria-expanded", "true");
  }

  function updateActiveSuggestion(nextIndex) {
    const options = suggestionsList.querySelectorAll(".suggestion-item");
    if (!options.length) return;
    options.forEach((el, idx) => {
      const isSelected = idx === nextIndex;
      el.classList.toggle("active", isSelected);
      el.setAttribute("aria-selected", isSelected ? "true" : "false");
      if (isSelected) {
        el.scrollIntoView({ block: "nearest" });
      }
    });
    activeIndex = nextIndex;
  }

  async function selectEmployee(item) {
    selectedEmployeeId = item.id;
    searchInput.value = item.name;
    searchStatus.textContent = "";
    hideSuggestions();

    try {
      const { res, data } = await apiFetch(
        `/api/employees/${encodeURIComponent(item.id)}`,
        { method: "GET" }
      );

      if (!res.ok || !data.ok || !data.employee) {
        hideResult();
        searchStatus.textContent = data.error || "Employee record not found.";
        return;
      }

      const emp = data.employee;
      empNameEl.textContent = emp.name || "Not Available";
      empSchoolEl.textContent = emp.school || "Not Available";
      empSgEl.textContent = emp.salaryGrade || "Not Available";
      empStepEl.textContent = emp.stepIncrement || "Not Available";
      empSalaryEl.textContent = formatPeso(emp.monthlySalary);
      empPbbEl.textContent = formatPeso(emp.pbbGross);
      resultCard.classList.remove("hidden");
      triggerCelebrationConfetti();
    } catch (err) {
      if (err.message !== "PORTAL_UNAVAILABLE" && err.message !== "UNAUTHORIZED") {
        hideResult();
        searchStatus.textContent = "Unable to retrieve employee record. Please try again.";
      }
    }
  }

  async function performSearch(query) {
    if (searchAbortController) {
      searchAbortController.abort();
    }
    searchAbortController = new AbortController();

    try {
      const { res, data } = await apiFetch(
        `/api/employees/search?q=${encodeURIComponent(query)}`,
        {
          method: "GET",
          signal: searchAbortController.signal,
        }
      );

      if (!res.ok) {
        hideSuggestions();
        searchStatus.textContent = data.error || "Unable to search records.";
        return;
      }

      const results = Array.isArray(data.results) ? data.results : [];
      if (results.length === 0) {
        hideSuggestions();
        searchStatus.textContent = "Employee record not found.";
      } else {
        searchStatus.textContent = "";
        renderSuggestions(results);
      }
    } catch (err) {
      if (
        err.name !== "AbortError" &&
        err.message !== "PORTAL_UNAVAILABLE" &&
        err.message !== "UNAUTHORIZED"
      ) {
        hideSuggestions();
        searchStatus.textContent = "Search failed. Please check your connection.";
      }
    }
  }

  searchInput.addEventListener("input", () => {
    const raw = searchInput.value;
    const compact = raw.replace(/\s+/g, "");

    selectedEmployeeId = null;
    hideResult();

    if (debounceTimer) {
      clearTimeout(debounceTimer);
    }

    if (compact.length < 2) {
      hideSuggestions();
      searchStatus.textContent = "";
      return;
    }

    debounceTimer = setTimeout(() => {
      performSearch(raw.trim());
    }, 180);
  });

  searchInput.addEventListener("keydown", (e) => {
    if (suggestionsList.classList.contains("hidden")) {
      if (e.key === "Enter") {
        e.preventDefault();
        if (!selectedEmployeeId && searchInput.value.trim().length > 0) {
          searchStatus.textContent = "Employee record not found.";
        }
      }
      return;
    }

    if (e.key === "ArrowDown") {
      e.preventDefault();
      const next = activeIndex < currentSuggestions.length - 1 ? activeIndex + 1 : 0;
      updateActiveSuggestion(next);
    } else if (e.key === "ArrowUp") {
      e.preventDefault();
      const prev = activeIndex > 0 ? activeIndex - 1 : currentSuggestions.length - 1;
      updateActiveSuggestion(prev);
    } else if (e.key === "Enter") {
      e.preventDefault();
      if (activeIndex >= 0 && currentSuggestions[activeIndex]) {
        selectEmployee(currentSuggestions[activeIndex]);
      } else {
        searchStatus.textContent = "Please select a matching employee from the suggestion list.";
      }
    } else if (e.key === "Escape") {
      hideSuggestions();
    }
  });

  searchForm.addEventListener("submit", (e) => {
    e.preventDefault();
    if (!selectedEmployeeId && searchInput.value.trim().length > 0) {
      searchStatus.textContent = "Employee record not found.";
    }
  });

  document.addEventListener("click", (e) => {
    if (!searchForm.contains(e.target)) {
      hideSuggestions();
    }
  });

  checkInitialStatus();
})();
