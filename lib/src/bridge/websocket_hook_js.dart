/// JavaScript WebSocket hook injected into the WebView so DT-POS's existing
/// `dispatchToLocalPrintRelay` and `scanLocalRelayPrinters` calls in
/// `src/lib/printBridge.ts` route directly through Flutter's TCP:9100 socket
/// without modifying the hosted WebApp at https://dt-pos-demo.ai.studio/.
String buildWebSocketHookScript() {
  return r'''
(function() {
  if (window.__dtPosBridgeInstalled) return;
  window.__dtPosBridgeInstalled = true;
  window.__dtPosNativeApp = true;

  var OriginalWebSocket = window.WebSocket;
  var sockets = Object.create(null);
  var nextSocketId = 1;

  function isLocalRelayUrl(rawUrl) {
    try {
      var u = new URL(String(rawUrl), window.location.href);
      if (u.protocol !== 'ws:' && u.protocol !== 'wss:') return false;
      var host = (u.hostname || '').toLowerCase();
      if (host === 'localhost' || host === '127.0.0.1' || host === '0.0.0.0') return true;
      if (u.port === '9191') return true;
      if (/^(192\.168\.|10\.|172\.(1[6-9]|2\d|3[01])\.)/.test(host)) return true;
      return false;
    } catch (_) {
      return false;
    }
  }

  function VirtualRelayWebSocket(url, protocols) {
    var self = this;
    this.url = String(url);
    this.protocol = '';
    this.extensions = '';
    this.bufferedAmount = 0;
    this.binaryType = 'blob';
    this.readyState = 0; // CONNECTING
    this.onopen = null;
    this.onmessage = null;
    this.onerror = null;
    this.onclose = null;
    this._listeners = { open: [], message: [], error: [], close: [] };
    this._id = String(nextSocketId++);
    sockets[this._id] = this;

    setTimeout(function() {
      if (self.readyState !== 0) return;
      self.readyState = 1; // OPEN
      self._emit('open', { type: 'open', target: self });
    }, 5);
  }

  VirtualRelayWebSocket.CONNECTING = 0;
  VirtualRelayWebSocket.OPEN = 1;
  VirtualRelayWebSocket.CLOSING = 2;
  VirtualRelayWebSocket.CLOSED = 3;

  VirtualRelayWebSocket.prototype._emit = function(type, eventObj) {
    var handler = this['on' + type];
    if (typeof handler === 'function') {
      try { handler.call(this, eventObj); } catch (e) { console.error(e); }
    }
    var list = this._listeners[type] || [];
    for (var i = 0; i < list.length; i++) {
      try { list[i].call(this, eventObj); } catch (e) { console.error(e); }
    }
  };

  VirtualRelayWebSocket.prototype.addEventListener = function(type, fn) {
    if (!this._listeners[type] || typeof fn !== 'function') return;
    if (this._listeners[type].indexOf(fn) === -1) {
      this._listeners[type].push(fn);
    }
  };

  VirtualRelayWebSocket.prototype.removeEventListener = function(type, fn) {
    var list = this._listeners[type];
    if (!list) return;
    var idx = list.indexOf(fn);
    if (idx !== -1) list.splice(idx, 1);
  };

  VirtualRelayWebSocket.prototype.send = function(data) {
    if (this.readyState !== 1) {
      throw new Error('VirtualRelayWebSocket is not open');
    }
    if (window.DtPosPrintBridge && typeof window.DtPosPrintBridge.postMessage === 'function') {
      window.DtPosPrintBridge.postMessage(JSON.stringify({
        socketId: this._id,
        payload: String(data)
      }));
    } else {
      this._emit('error', { type: 'error', target: this });
    }
  };

  VirtualRelayWebSocket.prototype.close = function(code, reason) {
    if (this.readyState === 3) return;
    this.readyState = 3; // CLOSED
    delete sockets[this._id];
    this._emit('close', {
      type: 'close',
      code: code || 1000,
      reason: reason || '',
      wasClean: true,
      target: this
    });
  };

  window.__dtPosBridgeDeliver = function(socketId, responseJsonString) {
    var sock = sockets[String(socketId)];
    if (!sock || sock.readyState === 3) return;
    sock._emit('message', {
      type: 'message',
      data: String(responseJsonString),
      target: sock
    });
  };

  function HookedWebSocket(url, protocols) {
    if (isLocalRelayUrl(url)) {
      return new VirtualRelayWebSocket(url, protocols);
    }
    return protocols !== undefined
      ? new OriginalWebSocket(url, protocols)
      : new OriginalWebSocket(url);
  }

  HookedWebSocket.CONNECTING = OriginalWebSocket.CONNECTING;
  HookedWebSocket.OPEN = OriginalWebSocket.OPEN;
  HookedWebSocket.CLOSING = OriginalWebSocket.CLOSING;
  HookedWebSocket.CLOSED = OriginalWebSocket.CLOSED;
  HookedWebSocket.prototype = OriginalWebSocket.prototype;

  window.WebSocket = HookedWebSocket;
})();
''';
}
