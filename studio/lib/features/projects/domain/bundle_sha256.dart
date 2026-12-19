import 'dart:typed_data';

class Sha256Sink {
  Sha256Sink() {
    reset();
  }

  static const List<int> _k = <int>[
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  final Uint32List _state = Uint32List(8);
  final Uint8List _buffer = Uint8List(64);
  final Uint32List _w = Uint32List(64);
  int _bufferLength = 0;
  int _totalLength = 0;
  bool _finalized = false;

  void reset() {
    _state[0] = 0x6a09e667;
    _state[1] = 0xbb67ae85;
    _state[2] = 0x3c6ef372;
    _state[3] = 0xa54ff53a;
    _state[4] = 0x510e527f;
    _state[5] = 0x9b05688c;
    _state[6] = 0x1f83d9ab;
    _state[7] = 0x5be0cd19;
    _bufferLength = 0;
    _totalLength = 0;
    _finalized = false;
  }

  void add(List<int> data, [int start = 0, int? end]) {
    if (_finalized) {
      throw StateError('SHA-256 sink already finalized');
    }
    final stop = end ?? data.length;
    var offset = start;
    while (offset < stop) {
      final remaining = 64 - _bufferLength;
      final available = stop - offset;
      final take = available < remaining ? available : remaining;
      for (var i = 0; i < take; i++) {
        _buffer[_bufferLength + i] = data[offset + i] & 0xff;
      }
      _bufferLength += take;
      offset += take;
      _totalLength += take;
      if (_bufferLength == 64) {
        _processBlock();
        _bufferLength = 0;
      }
    }
  }

  String digestHex() {
    if (!_finalized) {
      final bitLength = _totalLength * 8;
      _buffer[_bufferLength++] = 0x80;
      if (_bufferLength > 56) {
        while (_bufferLength < 64) {
          _buffer[_bufferLength++] = 0;
        }
        _processBlock();
        _bufferLength = 0;
      }
      while (_bufferLength < 56) {
        _buffer[_bufferLength++] = 0;
      }
      final high = (bitLength >> 32) & 0xffffffff;
      final low = bitLength & 0xffffffff;
      _buffer[56] = (high >> 24) & 0xff;
      _buffer[57] = (high >> 16) & 0xff;
      _buffer[58] = (high >> 8) & 0xff;
      _buffer[59] = high & 0xff;
      _buffer[60] = (low >> 24) & 0xff;
      _buffer[61] = (low >> 16) & 0xff;
      _buffer[62] = (low >> 8) & 0xff;
      _buffer[63] = low & 0xff;
      _processBlock();
      _bufferLength = 0;
      _finalized = true;
    }

    final out = StringBuffer();
    for (var i = 0; i < 8; i++) {
      out.write(_state[i].toRadixString(16).padLeft(8, '0'));
    }
    return out.toString();
  }

  void _processBlock() {
    for (var i = 0; i < 16; i++) {
      final j = i * 4;
      _w[i] = ((_buffer[j] << 24) |
              (_buffer[j + 1] << 16) |
              (_buffer[j + 2] << 8) |
              _buffer[j + 3]) &
          0xffffffff;
    }
    for (var i = 16; i < 64; i++) {
      final x = _w[i - 15];
      final y = _w[i - 2];
      final s0 = _rotr(x, 7) ^ _rotr(x, 18) ^ (x >> 3);
      final s1 = _rotr(y, 17) ^ _rotr(y, 19) ^ (y >> 10);
      _w[i] = (_w[i - 16] + s0 + _w[i - 7] + s1) & 0xffffffff;
    }

    var a = _state[0];
    var b = _state[1];
    var c = _state[2];
    var d = _state[3];
    var e = _state[4];
    var f = _state[5];
    var g = _state[6];
    var h = _state[7];

    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final temp1 = (h + s1 + ch + _k[i] + _w[i]) & 0xffffffff;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xffffffff;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }

    _state[0] = (_state[0] + a) & 0xffffffff;
    _state[1] = (_state[1] + b) & 0xffffffff;
    _state[2] = (_state[2] + c) & 0xffffffff;
    _state[3] = (_state[3] + d) & 0xffffffff;
    _state[4] = (_state[4] + e) & 0xffffffff;
    _state[5] = (_state[5] + f) & 0xffffffff;
    _state[6] = (_state[6] + g) & 0xffffffff;
    _state[7] = (_state[7] + h) & 0xffffffff;
  }

  static int _rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xffffffff;

  static String hex(List<int> bytes) {
    final sink = Sha256Sink()..add(bytes);
    return sink.digestHex();
  }
}
