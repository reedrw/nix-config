/*
 * BetterYouTubeEmbeds frame script, injected into Phoenix's CEF-rendered
 * YouTube embed pages.
 * Adapted from Vencord's betterYoutubeEmbeds plugin (playerFilter.js and
 * recoverEmbed.js) and PhoeCord's better_youtube_embeds adaptation of them.
 * Copyright (c) 2026 Vendicated and contributors, authors coolelectronics,
 * ImLvna and Ven, SPDX-License-Identifier: GPL-3.0-or-later.
 *
 * Runs in YouTube's and youtube-nocookie.com's /embed/ pages before the
 * page's own scripts, as the body of a function called with `settings`
 * (blockAds, fixBlockedEmbeds).
 */
if (settings.blockAds) {
    // The autoplay params route embeds into the server-rendered ad
    // variant. Re-navigate to the plain URL through the injector's CDP
    // channel: location.replace would carry a youtube.com referrer and
    // trip YouTube's embed-identity denial (152-4).
    try {
        const u = new URL(location.href);
        if (u.searchParams.has("autoplay") || u.searchParams.has("auto_play")) {
            u.searchParams.delete("autoplay");
            u.searchParams.delete("auto_play");
            if (u.href !== location.href) {
                location.replace(u.href);
                throw null;
            }
        }
    } catch (e) {
        // navigation requested (or no params): carry on with the page as-is
    }

    // The embed HTML inlines the player response as
    // PLAYER_VARS.embedded_player_response; strip ad fields at assignment
    // time, before the page's scripts consume it.
    const AD_FIELDS = ["adPlacements", "playerAds", "adSlots"];
    const stripConfig = (v) => {
        if (!v || typeof v !== "object") return v;
        for (const f of AD_FIELDS) {
            if (Object.hasOwn(v, f)) delete v[f];
        }
        const epr = v.embedded_player_response;
        if (typeof epr === "string") {
            try {
                const d = JSON.parse(epr);
                let changed = false;
                for (const f of AD_FIELDS) {
                    if (Object.hasOwn(d, f)) {
                        delete d[f];
                        changed = true;
                    }
                }
                if (changed) v.embedded_player_response = JSON.stringify(d);
            } catch (e) {}
        }
        return v;
    };
    for (const name of ["PLAYER_VARS", "ytcfg"]) {
        let cur;
        const adopt = (v) => {
            cur = stripConfig(v);
            if (
                name === "ytcfg" &&
                cur &&
                typeof cur.set === "function" &&
                !cur.__efWrapped
            ) {
                cur.__efWrapped = true;
                const inner = cur.set.bind(cur);
                cur.set = (k, ...rest) => {
                    if (k === "PLAYER_VARS") {
                        rest[0] = stripConfig(rest[0]);
                    } else if (k && typeof k === "object" && k.PLAYER_VARS) {
                        k.PLAYER_VARS = stripConfig(k.PLAYER_VARS);
                    }
                    return inner(k, ...rest);
                };
            }
        };
        // The evaluate can land after the page's own scripts have run (the
        // child-session addScript never fires on this CEF build); adopting
        // what is already there, stripped, keeps a late install from
        // shadowing the config behind an empty accessor, which would kill
        // the page's scripts and blind recover().
        if (window[name] !== undefined) {
            adopt(window[name]);
        }
        Object.defineProperty(window, name, {
            configurable: true,
            get: () => cur,
            set: (v) => adopt(v),
        });
    }

    // Display ads render in tpc.googlesyndication.com iframes overlaid on
    // the video; remove them (and their empty wrapper chain) on arrival.
    try {
        const AD_SRC =
            /googlesyndication|doubleclick|googleadservices|adsystem|googletagservices/;
        const scanNode = (node, kill) => {
            if (!node.querySelectorAll) return;
            for (const iframe of node.querySelectorAll("iframe, fencedframe")) {
                kill(iframe);
            }
            for (const el of node.querySelectorAll("*")) {
                if (el.shadowRoot) scanNode(el.shadowRoot, kill);
            }
        };
        const killAdIframes = () => {
            const kill = (iframe) => {
                let src = "";
                try {
                    src = iframe.src || iframe.getAttribute("src") || "";
                } catch (e) {}
                if (!AD_SRC.test(src)) return;
                let node = iframe;
                for (let i = 0; i < 4 && node.parentElement; i++) {
                    const parent = node.parentElement;
                    const only =
                        parent.children.length === 1 &&
                        !parent.previousElementSibling &&
                        !parent.nextElementSibling;
                    node = parent;
                    if (!only) break;
                }
                node.remove();
            };
            scanNode(document, kill);
        };
        const schedule = () => {
            try {
                killAdIframes();
            } catch (e) {}
        };
        schedule();
        new MutationObserver(schedule).observe(document.documentElement, {
            childList: true,
            subtree: true,
            attributes: true,
            attributeFilter: ["src", "srcdoc"],
        });
        setInterval(schedule, 500);
    } catch (e) {}

    // The embed page may hand the player response to the player frame via
    // postMessage; a capture-phase listener registered at document start
    // runs before the player's own listeners and can strip ad fields in
    // place.
    try {
        addEventListener(
            "message",
            (e) => {
                try {
                    const d = e.data;
                    if (d && typeof d === "object") {
                        for (const field of AD_FIELDS) {
                            if (Object.hasOwn(d, field)) delete d[field];
                        }
                        const inner = d.playerResponse;
                        if (inner && typeof inner === "object") {
                            for (const field of AD_FIELDS) {
                                if (Object.hasOwn(inner, field)) delete inner[field];
                            }
                        }
                    }
                } catch (err) {}
            },
            true,
        );
    } catch (e) {}

    // The embed player may fetch the player response over XHR: own-property
    // getters shadow the prototype accessors and strip ad fields before the
    // page sees them.
    try {
        const playerUrlRe = /\/youtubei\/v1\/player(\?|$)/;
        const protoText = Object.getOwnPropertyDescriptor(
            XMLHttpRequest.prototype,
            "responseText",
        ).get;
        const protoResp = Object.getOwnPropertyDescriptor(
            XMLHttpRequest.prototype,
            "response",
        ).get;
        const strip = (xhr, raw) => {
            if (!playerUrlRe.test(xhr.__efUrl || "")) return raw;
            try {
                const data = JSON.parse(raw);
                let changed = false;
                for (const field of AD_FIELDS) {
                    if (data && Object.hasOwn(data, field)) {
                        delete data[field];
                        changed = true;
                    }
                }
                return changed ? JSON.stringify(data) : raw;
            } catch (e) {
                return raw;
            }
        };
        const nativeOpen = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function (method, url, ...rest) {
            try {
                this.__efUrl = String(url);
                if (playerUrlRe.test(this.__efUrl)) {
                    const self = this;
                    Object.defineProperty(self, "responseText", {
                        get: () => strip(self, protoText.call(self)),
                        configurable: true,
                    });
                    Object.defineProperty(self, "response", {
                        get: () => {
                            const raw = protoResp.call(self);
                            return typeof raw === "string"
                                ? strip(self, raw)
                                : raw;
                        },
                        configurable: true,
                    });
                }
            } catch (e) {}
            return nativeOpen.call(this, method, url, ...rest);
        };
    } catch (e) {}

    // The player gates audible autoplay behind user activation. Report the
    // play button's centre over the console channel; the injector answers
    // with a synthetic trusted CDP click, which carries activation.
    try {
        let reported = false;
        const report = () => {
            if (reported) return;
            const btn = document.querySelector(
                ".ytp-large-play-button, .ytmCuedOverlayPlayButton, .ytp-play-button",
            );
            const v = document.querySelector("video");
            if (btn && v && v.paused) {
                const r = btn.getBoundingClientRect();
                if (r.width > 0) {
                    reported = true;
                    console.log(
                        "EFDIAG playbtn " +
                            Math.round(r.left + r.width / 2) +
                            " " +
                            Math.round(r.top + r.height / 2),
                    );
                }
            }
        };
        let tries = 0;
        const poll = () => {
            if (tries++ > 60) return;
            report();
            setTimeout(poll, 500);
        };
        poll();
        setInterval(() => console.log("EFDIAG tick"), 2000);
    } catch (e) {}

    const installed = Symbol.for("better-discord-embeds.blockAds");
    if (!window[installed]) {
        window[installed] = true;

        const playerUrl = `${location.origin}/youtubei/v1/player`;
        const readText = Response.prototype.text;
        const readJson = Response.prototype.json;

        const isPlayerResponse = (url) =>
            url === playerUrl || url.startsWith(`${playerUrl}?`);

        const removeAds = (data) => {
            if (!data || typeof data !== "object") {
                return false;
            }
            let changed = false;
            for (const field of AD_FIELDS) {
                if (Object.hasOwn(data, field)) {
                    delete data[field];
                    changed = true;
                }
            }
            return changed;
        };

        // Fetch-level interception: robust against any read path the player
        // uses (text/json/arrayBuffer/stream).
        const nativeFetch = window.fetch;
        window.fetch = async function (input, init) {
            const url =
                typeof input === "string"
                    ? input
                    : input instanceof URL
                      ? input.href
                      : (input?.url ?? "");
            const resp = await nativeFetch.call(this, input, init);
            if (!isPlayerResponse(url)) return resp;
            try {
                const text = await resp.clone().text();
                const data = JSON.parse(text);
                if (!removeAds(data)) return resp;
                const headers = new Headers(resp.headers);
                headers.delete("content-length");
                headers.delete("content-encoding");
                return new Response(JSON.stringify(data), {
                    status: resp.status,
                    statusText: resp.statusText,
                    headers,
                });
            } catch (e) {
                return resp;
            }
        };

        Response.prototype.text = async function () {
            const text = await readText.call(this);
            if (!isPlayerResponse(this.url)) {
                return text;
            }
            try {
                const data = JSON.parse(text);
                if (removeAds(data)) {
                    return JSON.stringify(data);
                }
            } catch {
                // Let the player handle errors in the original response.
            }
            return text;
        };

        Response.prototype.json = async function () {
            const data = await readJson.call(this);
            if (isPlayerResponse(this.url)) {
                removeAds(data);
            }
            return data;
        };
    }
}

if (settings.fixBlockedEmbeds) {
    const recover = () => {
        const embed = window.ytcfg?.get("PLAYER_VARS")?.embedded_player_response;
        if (typeof embed !== "string") {
            return;
        }

        let playability;
        try {
            playability = JSON.parse(embed).previewPlayabilityStatus;
        } catch {
            return;
        }

        const identityDenied =
            playability?.errorCode ===
            "PLAYABILITY_ERROR_CODE_EMBEDDER_IDENTITY_DENIED";
        if (location.hostname === "www.youtube-nocookie.com") {
            // Avoid infinite reload loops by only reloading if the referrer
            // is the main YouTube site.
            if (identityDenied && document.referrer.startsWith("https://www.youtube.com/")) {
                location.reload();
            }
            return;
        }

        const interstitial =
            playability?.errorScreen?.playerInterstitialRenderer?.content
                ?.interstitialViewModel;
        const embeddingBlocked =
            playability?.status === "UNPLAYABLE" &&
            interstitial?.description?.content?.includes("feature=emb_err_woyt");
        if (identityDenied || embeddingBlocked) {
            const url = new URL(location.href);
            url.hostname = "www.youtube-nocookie.com";
            location.replace(url);
        }
    };

    // The page's player variables exist only once its own scripts have run.
    if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", recover, { once: true });
    } else {
        recover();
    }
}
