#pragma once
// Common messages stay inline in the connection GrowBuf. Larger buffers
// on an owner loop borrow a 16 KiB block from its stable TopStack pool.
// Very large messages and migrating workers use individually owned arrays.
struct Block {
  char bytes[16384];
  Block() : bytes{} {}
};
using Blocks = ts::SlotPool<Block>;
template <size_t Inline> struct Bytes {
  char small[Inline];
  size_t length = 0, cap = Inline;
  Block *block = nullptr;
  Blocks *pool = nullptr;
  std::unique_ptr<char[]> big;
  char *data() { return big ? big.get() : block ? block->bytes : small; }
  size_t size() const { return length; }
  bool empty() const { return !length; }
  operator SV() { return {data(), length}; }
  void clear() {
    length = 0;
    if (big) {
      big.reset();
      cap = block ? sizeof(Block) : Inline;
    }
  }
  void release() {
    clear();
    if (block) {
      pool->free(block);
      block = nullptr;
      cap = Inline;
    }
  }
  void append(const char *p, size_t n) {
    if (!n)
      return;
    if (length + n > cap) {
      auto old = data();
      if (pool && length + n <= sizeof(Block)) {
        block = pool->make();
        if (block) {
          memcpy(block->bytes, old, length);
          cap = sizeof(Block);
        }
      }
      if (length + n > cap) {
        cap = std::bit_ceil(length + n);
        auto next = std::make_unique_for_overwrite<char[]>(cap);
        memcpy(next.get(), old, length);
        big = std::move(next);
      }
    }
    memcpy(data() + length, p, n);
    length += n;
  }
  void operator+=(SV s) { append(s.data(), s.size()); }
  void consume(size_t n) {
    if (n == length)
      clear();
    else {
      length -= n;
      memmove(data(), data() + n, length);
    }
  }
};
