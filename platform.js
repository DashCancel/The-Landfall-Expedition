// Connects the expedition page to Supabase and gives the DM a login.
(() => {
  const { url, key } = window.EXPEDITION || {};
  if (!url || !key || !window.supabase) { window.claude = { use: async () => null }; return; }
  const sb = window.supabase.createClient(url, key);
  const cache = new Map(), listeners = new Map();
  const fail = e => { throw { code: e?.code === "42501" ? "invalid_argument" : "unavailable", message: e?.message || "" }; };
  const rows = c => cache.get(c) || cache.set(c, new Map()).get(c);
  const emit = c => (listeners.get(c) || []).forEach(f => f({
    metadata: { fromCache: false },
    docs: [...rows(c)].map(([id, d]) => ({ id, exists: true, data: () => d }))
  }));
  // When each record last changed here, so a slow reload never puts back something older
  let tick = 0; const touched = new Map(), touch = (c, id) => touched.set(c + "/" + id, ++tick);
  async function fetchAll(first) {
    const all = [], size = 1000, began = tick;
    for (let from = 0; ; from += size) {
      const { data, error } = await sb.from("records").select("collection,id,data").order("collection").order("id").range(from, from + size - 1);
      if (error) fail(error);
      all.push(...data);
      if (data.length < size) break;
    }
    const before = first ? [] : [...cache.keys()];
    const newer = [...touched].filter(([, t]) => t > began).map(([k]) => { const [c, id] = k.split("/"); return [c, id, cache.get(c)?.get(id)]; });
    cache.clear();
    all.forEach(r => rows(r.collection).set(r.id, r.data));
    newer.forEach(([c, id, d]) => d === undefined ? rows(c).delete(id) : rows(c).set(id, d));
    new Set([...listeners.keys(), ...before]).forEach(emit);
  }
  let started, loaded = false;
  const start = () => started ??= (async () => {
    let joined = false;
    sb.channel("records").on("postgres_changes", { event: "*", schema: "public", table: "records" }, p => {
      const r = p.eventType === "DELETE" ? p.old : p.new;
      if (!r?.collection) return;
      touch(r.collection, r.id);
      p.eventType === "DELETE" ? rows(r.collection).delete(r.id) : rows(r.collection).set(r.id, r.data);
      emit(r.collection);
    }).subscribe(s => { if (s === "SUBSCRIBED") { if (joined) fetchAll().catch(() => {}); joined = true; } });
    await fetchAll(true);
    loaded = true;
    // Catches anything missed while a phone was asleep
    document.addEventListener("visibilitychange", () => { if (!document.hidden) fetchAll().catch(() => {}); });
  })();
  const merge = (a, b) => { const o = { ...a }; for (const k in b) o[k] = b[k] && typeof b[k] === "object" && !Array.isArray(b[k]) && o[k] && typeof o[k] === "object" && !Array.isArray(o[k]) ? merge(o[k], b[k]) : b[k]; return o; };
  const doc = path => {
    const [c, id] = path.split("/");
    const put = async data => {
      const { error } = await sb.from("records").upsert({ collection: c, id, data, updated_at: new Date().toISOString() });
      if (error) fail(error);
      rows(c).set(id, JSON.parse(JSON.stringify(data))); touch(c, id); emit(c);
    };
    return {
      set: put,
      update: async part => {
        const { data, error } = await sb.from("records").select("data").eq("collection", c).eq("id", id).maybeSingle();
        if (error) fail(error);
        if (!data) throw { code: "invalid_argument", message: "missing" };
        await put(merge(data.data, part));
      },
      delete: async () => {
        const { data, error } = await sb.from("records").delete().eq("collection", c).eq("id", id).select("id");
        if (error) fail(error);
        if (!data.length && rows(c).has(id)) throw { code: "invalid_argument", message: "refused" };
        rows(c).delete(id); touch(c, id); emit(c);
      }
    };
  };
  const db = {
    doc,
    collection: c => ({ onSnapshot: (next, err) => {
      if (!listeners.has(c)) listeners.set(c, []);
      listeners.get(c).push(next);
      if (loaded) queueMicrotask(() => emit(c)); else start().catch(e => err?.(e));
    } })
  };
  const isDM = (async () => {
    const { data: { session } } = await sb.auth.getSession();
    if (!session) return false;
    const { data, error } = await sb.rpc("is_dm");
    return !error && data === true;
  })().catch(() => false);
  window.claude = { use: async n => n === "db" ? db : n === "user" ? { canEdit: () => isDM } : null,
    sendReport: async v => {
      const { error } = await sb.rpc("submit_report", { p_code: v.code, p_title: v.title, p_body: v.body, p_author: v.author || "", p_lead: !!v.lead });
      if (error) throw Error(({ bad_code: "That code is not right. Check it with your DM.", empty: "Fill in the headline and what happened.", too_long: "That report is too long. Split it into two.", too_many: "Your group has sent a lot of reports just now. Try again in ten minutes." })[error.message] || "Not sent. Your text is saved on this device, so try again in a moment.");
      await fetchAll().catch(() => {});
    },
    sendNpc: async v => {
      const { error } = await sb.rpc("submit_npc", { p_code: v.code, p_text: v.text, p_npc: v.npc || "", p_name: v.name || "", p_who: v.who || "", p_place: v.place || "", p_mood: v.mood || "", p_author: v.author || "" });
      if (error) throw Error(({ bad_code: "That code is not right. Check it with your DM.", empty: "Fill in the name and what you know.", too_long: "That is too long. Send it in two parts.", exists: "Someone has already added an NPC with that name. Find them in the list and add what you know there.", gone: "The DM has removed this NPC.", too_many: "Your group has sent a lot just now. Try again in ten minutes." })[error.message] || "Not sent. Your text is saved on this device, so try again in a moment.");
      await fetchAll().catch(() => {});
    },
    // Anyone may move crews until the DM locks the plan. The database checks both
    setCrew: async (job, n, s) => {
      const { data, error } = await sb.rpc("set_crew", { p_job: job, p_n: n, p_s: s });
      if (error) {
        await fetchAll().catch(() => {});
        throw Error(({ locked: "The DM has just locked the plan, so that change was not saved.", gone: "The DM has removed that job." })[error.message] || "That change was not saved. Check your connection and try again.");
      }
      rows("expedition").set("week", data); touch("expedition", "week"); emit("expedition");
    },
    // Anyone may choose what the camp builds first, until the DM locks the plan
    setFocus: async project => {
      const { data, error } = await sb.rpc("set_focus", { p_project: project });
      if (error) {
        await fetchAll().catch(() => {});
        throw Error(({ locked: "The DM has just locked the plan, so that change was not saved.", gone: "The DM has removed that project." })[error.message] || "That change was not saved. Check your connection and try again.");
      }
      rows("expedition").set("week", data); touch("expedition", "week"); emit("expedition");
    } };

  addEventListener("DOMContentLoaded", async () => {
    const foot = document.createElement("footer");
    foot.className = "wrap"; foot.style.paddingBlock = "24px";
    foot.innerHTML = `<button id="auth" class="txt">DM login</button><dialog id="login"><h3>DM login</h3><form id="loginForm" style="display:grid;gap:12px;margin-top:14px"><label>Email<br><input id="loginEmail" type="email" autocomplete="username" required style="width:100%"></label><label>Password<br><input id="loginPass" type="password" autocomplete="current-password" required style="width:100%"></label><p id="loginErr" role="alert" style="color:var(--hot);font-weight:700"></p><div class="row"><button class="go">Log in</button><button type="button" id="loginNo">Cancel</button></div></form></dialog>`;
    document.body.append(foot);
    const $ = i => document.getElementById(i);
    const { data: { session } } = await sb.auth.getSession();
    if (session) $("auth").textContent = "Log out";
    $("auth").onclick = async () => { if (session) { await sb.auth.signOut(); location.reload(); } else $("login").showModal(); };
    $("loginNo").onclick = () => $("login").close();
    $("loginForm").onsubmit = async e => {
      e.preventDefault();
      const { error } = await sb.auth.signInWithPassword({ email: $("loginEmail").value.trim(), password: $("loginPass").value });
      $("loginPass").value = "";
      if (error) $("loginErr").textContent = "That email and password did not work."; else location.reload();
    };
  });
})();
