/* Nonblocking flag for a socket.
   fcntl is variadic. A COBOL CALL does not pass its third argument
   through to Darwin or Linux, so the flag is set here. */

#include <fcntl.h>

int cafecito_nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0) {
        return -1;
    }
    if (fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
        return -1;
    }
    return 0;
}
