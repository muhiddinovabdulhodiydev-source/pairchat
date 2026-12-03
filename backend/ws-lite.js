'use strict';

const crypto = require('crypto');
const EventEmitter = require('events');

const GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
const MAX_FRAME_BYTES = 2 * 1024 * 1024; // 2 MB cap per frame / reassembled message

function encodeFrame(opcode, payloadBuffer) {
  const payload = Buffer.isBuffer(payloadBuffer)
    ? payloadBuffer
    : Buffer.from(String(payloadBuffer || ''), 'utf8');
  const len = payload.length;
  let header;
  if (len < 126) {
    header = Buffer.alloc(2);
    header[0] = 0x80 | opcode;
    header[1] = len;
  } else if (len < 65536) {
    header = Buffer.alloc(4);
    header[0] = 0x80 | opcode;
    header[1] = 126;
    header.writeUInt16BE(len, 2);
  } else {
    header = Buffer.alloc(10);
    header[0] = 0x80 | opcode;
    header[1] = 127;
    header.writeBigUInt64BE(BigInt(len), 2);
  }
  return Buffer.concat([header, payload]);
}

class SimpleWebSocket extends EventEmitter {
  constructor(socket, head = null) {
    super();
    this.socket = socket;
    this.readyState = 1; // OPEN
    this._buffer = Buffer.alloc(0);
    this._fragments = [];
    this._fragmentsBytes = 0;

    socket.on('data', (chunk) => this._onData(chunk));
    socket.on('close', () => {
      if (this.readyState !== 3) {
        this.readyState = 3;
        this.emit('close');
      }
    });
    socket.on('error', (err) => {
      if (this.listenerCount('error') > 0) {
        this.emit('error', err);
      }
      this.close(1011, 'Socket error');
    });

    if (head && head.length > 0) {
      setImmediate(() => {
        if (this.readyState === 1) {
          this._onData(head);
        }
      });
    }
  }

  send(data) {
    if (this.readyState !== 1) return;
    try {
      this.socket.write(encodeFrame(0x1, Buffer.from(String(data), 'utf8')));
    } catch {
      this.close();
    }
  }

  ping() {
    if (this.readyState !== 1) return;
    try {
      this.socket.write(encodeFrame(0x9, Buffer.alloc(0)));
    } catch {
      this.close();
    }
  }

  close(code = 1000, reason = '') {
    if (this.readyState === 3) return;
    this.readyState = 3;
    this._buffer = Buffer.alloc(0);
    this._fragments = [];
    this._fragmentsBytes = 0;
    try {
      const reasonBuf = Buffer.from(String(reason), 'utf8');
      const payload = Buffer.alloc(2 + reasonBuf.length);
      payload.writeUInt16BE(code, 0);
      reasonBuf.copy(payload, 2);
      this.socket.write(encodeFrame(0x8, payload));
    } catch {
      // ignore
    }
    try {
      this.socket.end();
    } catch {
      // ignore
    }
    this.emit('close');
  }

  _onData(chunk) {
    if (this.readyState !== 1 || !chunk || chunk.length === 0) return;
    if (this._buffer.length + chunk.length > MAX_FRAME_BYTES + 64) {
      this.close(1009, 'Message too big');
      return;
    }
    this._buffer = this._buffer.length === 0 ? Buffer.from(chunk) : Buffer.concat([this._buffer, chunk]);
    while (this._buffer.length >= 2) {
      const firstByte = this._buffer[0];
      const secondByte = this._buffer[1];
      const fin = (firstByte & 0x80) !== 0;
      const opcode = firstByte & 0x0f;
      const masked = (secondByte & 0x80) !== 0;
      let payloadLen = secondByte & 0x7f;
      let offset = 2;

      if (payloadLen === 126) {
        if (this._buffer.length < 4) return;
        payloadLen = this._buffer.readUInt16BE(2);
        offset = 4;
      } else if (payloadLen === 127) {
        if (this._buffer.length < 10) return;
        const bigLen = this._buffer.readBigUInt64BE(2);
        if (bigLen > BigInt(MAX_FRAME_BYTES)) {
          this.close(1009, 'Message too big');
          return;
        }
        payloadLen = Number(bigLen);
        offset = 10;
      }

      if (payloadLen > MAX_FRAME_BYTES) {
        this.close(1009, 'Message too big');
        return;
      }

      const maskLen = masked ? 4 : 0;
      if (this._buffer.length < offset + maskLen + payloadLen) return;

      let maskKey = null;
      if (masked) {
        maskKey = this._buffer.subarray(offset, offset + 4);
        offset += 4;
      }

      const payload = Buffer.from(this._buffer.subarray(offset, offset + payloadLen));
      const remaining = this._buffer.length - (offset + payloadLen);
      this._buffer = remaining === 0 ? Buffer.alloc(0) : Buffer.from(this._buffer.subarray(offset + payloadLen));

      if (masked && maskKey) {
        for (let i = 0; i < payload.length; i++) {
          payload[i] ^= maskKey[i % 4];
        }
      }

      if (opcode === 0x8) {
        this.close();
        return;
      } else if (opcode === 0x9) {
        // Ping -> Pong
        if (this.readyState === 1) {
          try {
            this.socket.write(encodeFrame(0xA, payload));
          } catch {
            this.close();
            return;
          }
        }
      } else if (opcode === 0xA) {
        // Pong — ignore
      } else if (opcode === 0x1 || opcode === 0x2) {
        if (fin && this._fragments.length === 0) {
          this.emit('message', payload);
        } else {
          this._fragments = [payload];
          this._fragmentsBytes = payload.length;
          if (fin) {
            const full = Buffer.concat(this._fragments);
            this._fragments = [];
            this._fragmentsBytes = 0;
            this.emit('message', full);
          }
        }
      } else if (opcode === 0x0) {
        // Continuation frame
        if (this._fragments.length === 0) continue;
        this._fragmentsBytes += payload.length;
        if (this._fragmentsBytes > MAX_FRAME_BYTES) {
          this.close(1009, 'Message too big');
          return;
        }
        this._fragments.push(payload);
        if (fin) {
          const full = Buffer.concat(this._fragments);
          this._fragments = [];
          this._fragmentsBytes = 0;
          this.emit('message', full);
        }
      }
    }
  }
}

class SimpleWebSocketServer extends EventEmitter {
  constructor({ server, path = '/ws' }) {
    super();
    this.path = path;
    server.on('upgrade', (req, socket, head) => {
      socket.on('error', () => {
        try {
          socket.destroy();
        } catch {
          // ignore
        }
      });
      const urlPath = (req.url || '').split('?')[0];
      if (urlPath !== this.path) {
        try {
          socket.write('HTTP/1.1 404 Not Found\r\n\r\n');
        } catch {
          // ignore
        }
        socket.destroy();
        return;
      }
      const key = req.headers['sec-websocket-key'];
      if (!key) {
        try {
          socket.write('HTTP/1.1 400 Bad Request\r\n\r\n');
        } catch {
          // ignore
        }
        socket.destroy();
        return;
      }
      const accept = crypto.createHash('sha1').update(key + GUID).digest('base64');
      try {
        socket.write(
          'HTTP/1.1 101 Switching Protocols\r\n' +
          'Upgrade: websocket\r\n' +
          'Connection: Upgrade\r\n' +
          `Sec-WebSocket-Accept: ${accept}\r\n\r\n`
        );
      } catch {
        socket.destroy();
        return;
      }
      const ws = new SimpleWebSocket(socket, head);
      this.emit('connection', ws, req);
    });
  }
}

module.exports = { SimpleWebSocketServer, SimpleWebSocket };
