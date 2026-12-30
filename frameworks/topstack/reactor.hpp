#pragma once
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <liburing.h>
#include <poll.h>
#include <sys/epoll.h>
#include <unistd.h>

// Both backends report readiness. Each ring registration produces exactly
// one completion. Rearm after servicing, never while a timer owns the slot.
struct Reactor {
  int ep = -1;
  io_uring ring{};
  bool oneshot;
  explicit Reactor(bool useRing) : oneshot(useRing) {
    if (useRing) {
      int rc = io_uring_queue_init(4096, &ring, 0);
      if (rc < 0) {
        errno = -rc;
        perror("io_uring_queue_init");
        exit(2);
      }
    } else
      ep = checked(epoll_create1(EPOLL_CLOEXEC));
  }
  ~Reactor() {
    if (oneshot)
      io_uring_queue_exit(&ring);
    else
      close(ep);
  }
  void flush() {
    while (io_uring_sq_ready(&ring)) {
      int rc = io_uring_submit(&ring);
      if (rc == -EINTR)
        continue;
      if (rc <= 0) {
        errno = rc < 0 ? -rc : EIO;
        checked(-1);
      }
    }
  }
  void watch(int fd, unsigned id, unsigned mask, int op = EPOLL_CTL_ADD) {
    if (!oneshot) {
      epoll_event e{};
      e.data.u32 = id;
      e.events = mask;
      checked(epoll_ctl(ep, op, fd, &e));
      return;
    }
    auto sqe = io_uring_get_sqe(&ring);
    if (!sqe) {
      flush();
      sqe = io_uring_get_sqe(&ring);
    }
    if (!sqe) {
      errno = EBUSY;
      checked(-1);
    }
    io_uring_prep_poll_add(sqe, fd, mask == EPOLLOUT ? POLLOUT : POLLIN);
    io_uring_sqe_set_data64(sqe, id);
  }
  void park(int fd) {
    if (!oneshot)
      checked(epoll_ctl(ep, EPOLL_CTL_DEL, fd, nullptr));
  }
  int wait(epoll_event *events, int cap, int timeout) {
    if (!oneshot)
      return epoll_wait(ep, events, cap, timeout);
    flush();
    io_uring_cqe *cqe = nullptr;
    __kernel_timespec ts{timeout / 1000, (timeout % 1000) * 1000000LL};
    int r = timeout < 0 ? io_uring_wait_cqe(&ring, &cqe)
                        : io_uring_wait_cqe_timeout(&ring, &cqe, &ts);
    if (r == -ETIME || r == -EINTR)
      return 0;
    if (r < 0) {
      errno = -r;
      return -1;
    }
    int n = 0;
    do {
      auto &out = events[n++];
      out.data.u64 = io_uring_cqe_get_data64(cqe);
      out.events = cqe->res < 0 ? unsigned(EPOLLERR) : unsigned(cqe->res);
      io_uring_cqe_seen(&ring, cqe);
    } while (n < cap && io_uring_peek_cqe(&ring, &cqe) == 0);
    return n;
  }
};
