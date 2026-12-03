// ==UserScript==
// @name         Fluidd - Keep Webcam Alive in Background
// @namespace    Violentmonkey Scripts
// @match        http://printer-ip/*
// @grant        none
// @inject-into  page
// @run-at       document-start
// @version      0.2
// @author       davkg
// @homepageURL  https://github.com/davkg/snapmaker-u1
// @description  Stop Fluidd from tearing down the webcam stream (WebRTC, MJPEG, ...) the moment the tab is hidden; keep it alive for a grace period instead
// ==/UserScript==

// Set @match above to your printer's Fluidd address, e.g. http://192.0.2.10/*

(function () {
    'use strict';

    // How long the stream keeps running after the tab is hidden. Come back within this
    // window and the stream is still live: no reconnect. Infinity = never stop.
    const GRACE_MS = 15 * 60 * 1000;

    // Why this is needed (Fluidd v1.37.7, camera base class in assets/camera-*.js):
    //
    //   mounted()       { document.addEventListener('visibilitychange', this.checkPlayback) }
    //   checkPlayback() { document.hidden ? this.stopPlayback() : this.startPlayback() }
    //
    // For webrtc-camerastreamer, stopPlayback() closes the RTCPeerConnection and
    // startPlayback() negotiates a brand-new one. We wrap only that listener. Vue 2 binds
    // component methods with Function.prototype.bind, so its name is "bound checkPlayback".
    const TARGET_LISTENER = 'bound checkPlayback';

    const origAdd = EventTarget.prototype.addEventListener;
    const origRemove = EventTarget.prototype.removeEventListener;
    const wrappers = new WeakMap(); // Fluidd's bound listener -> our wrapper

    // setTimeout fires immediately for delays above 2^31-1 ms (~24.8 days).
    const MAX_TIMEOUT_MS = 2 ** 31 - 1;

    // Track the page's WebRTC connections, so that on return we can tell whether the
    // kept-alive stream actually survived. Fluidd only retries a failed *setup*; nothing
    // watches an established connection, so one that dies while hidden (laptop sleep,
    // Wi-Fi drop, printer reboot) would otherwise stay frozen until a page reload.
    const peerConnections = new Set();
    if (typeof window.RTCPeerConnection === 'function') {
        window.RTCPeerConnection = new Proxy(window.RTCPeerConnection, {
            construct(target, args, newTarget) {
                const pc = Reflect.construct(target, args, newTarget);
                peerConnections.add(pc);
                return pc;
            },
        });
    }

    function anyStreamDead() {
        let dead = false;
        for (const pc of peerConnections) {
            // close() fires no event, so prune closed connections here.
            if (pc.connectionState === 'closed') peerConnections.delete(pc);
            else if (pc.connectionState === 'failed' || pc.connectionState === 'disconnected') dead = true;
        }
        return dead;
    }

    // Run Fluidd's handler as if the tab were hidden, i.e. stopPlayback().
    function callWhileHidden(fn) {
        Object.defineProperty(document, 'hidden', { get: () => true, configurable: true });
        try {
            fn();
        } finally {
            delete document.hidden; // back to the Document.prototype getter
        }
    }

    function makeWrapper(listener) {
        let hiddenAt = null;  // when the tab was hidden, while Fluidd hasn't been told yet
        let timer = null;     // pending delayed stop
        let stopped = false;  // whether Fluidd has actually been told the tab is hidden

        const wrapper = function (event) {
            if (document.hidden) {
                if (stopped || hiddenAt !== null) return;
                hiddenAt = Date.now();
                if (!Number.isFinite(GRACE_MS)) return;
                timer = setTimeout(() => {
                    timer = null;
                    if (!document.hidden) return;
                    hiddenAt = null;
                    stopped = true;
                    console.debug('[webcam-keepalive] grace period over, letting Fluidd stop the stream');
                    listener.call(this, event);
                }, Math.min(GRACE_MS, MAX_TIMEOUT_MS));
            } else if (stopped) {
                stopped = false;
                listener.call(this, event);
            } else if (hiddenAt !== null) {
                // Back before the stop fired. Timers don't run during system sleep, so
                // also check wall-clock time, and whether the connection survived.
                clearTimeout(timer);
                timer = null;
                const away = Date.now() - hiddenAt;
                hiddenAt = null;
                if (away >= GRACE_MS || anyStreamDead()) {
                    console.debug(`[webcam-keepalive] stream stale after ${Math.round(away / 1000)} s away, reconnecting`);
                    callWhileHidden(() => listener.call(this, event)); // stopPlayback()
                    listener.call(this, event);                        // startPlayback()
                }
                // Otherwise the stream is still live: swallow the event (forwarding it
                // would start a second connection on top of the running one).
            }
        };
        wrapper.cancel = () => {
            clearTimeout(timer);
            timer = null;
            hiddenAt = null;
        };
        return wrapper;
    }

    const isTarget = (type, listener) =>
        type === 'visibilitychange' && typeof listener === 'function' && listener.name === TARGET_LISTENER;

    // Patch only `document`, not EventTarget.prototype, so nothing else is affected.
    document.addEventListener = function (type, listener, options) {
        if (isTarget(type, listener)) {
            let wrapper = wrappers.get(listener);
            if (!wrapper) {
                wrapper = makeWrapper(listener);
                wrappers.set(listener, wrapper);
            }
            return origAdd.call(this, type, wrapper, options);
        }
        return origAdd.call(this, type, listener, options);
    };

    document.removeEventListener = function (type, listener, options) {
        const wrapper = type === 'visibilitychange' ? wrappers.get(listener) : undefined;
        if (wrapper) {
            // Camera component destroyed (navigated away, camera removed): drop any
            // pending delayed stop; Fluidd's beforeDestroy already stops playback itself.
            wrapper.cancel();
            wrappers.delete(listener);
            return origRemove.call(this, type, wrapper, options);
        }
        return origRemove.call(this, type, listener, options);
    };
})();
