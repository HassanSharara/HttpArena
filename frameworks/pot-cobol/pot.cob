       >>SOURCE FORMAT FREE
*> pot - an HTCPCP (RFC 2324) coffee pot, for HttpArena's December Hackathon.
*>
*> COBOL from the socket up. The program CALLs the C library for the system calls -
*> socket, setsockopt, bind, listen, accept4, epoll, recvfrom, sendto, close, fork - and
*> does the rest itself: HTTP/1.1 with keep-alive and pipelining, then the pot's rules.
*>
*> One process per CPU the container may run on. Each opens its own listening socket on
*> port 8080 with SO_REUSEPORT, so that the kernel spreads new connections over them,
*> and runs its own epoll loop over the connections it accepted.
*>
*> Written for what GnuCOBOL makes of it. What runs for every request keeps to the
*> statements cobc compiles to plain C: ADD and SUBTRACT on binary items, a MOVE between
*> items of one size, comparisons with literals, reference modification, SET. It stays
*> away from what goes through libcob: COMPUTE, MULTIPLY and DIVIDE (decimal arithmetic
*> on GMP), a MOVE of a numeric literal or between binary items of different sizes, the
*> intrinsic functions, and a CALL that RETURNS into a binary item (cob_set_int). Calls
*> return into a POINTER instead, whose low half is the C function's int.
IDENTIFICATION DIVISION.
PROGRAM-ID. pot.

DATA DIVISION.
WORKING-STORAGE SECTION.

*> ── Linux on x86-64 ─────────────────────────────────────────────────────────
78 AF-INET          VALUE 2.
78 SOCK-STREAM-NB   VALUE 2049.             *> SOCK_STREAM | SOCK_NONBLOCK
78 SOCK-NONBLOCK    VALUE 2048.
78 SOL-SOCKET       VALUE 1.
78 SO-REUSEADDR     VALUE 2.
78 SO-REUSEPORT     VALUE 15.
78 IPPROTO-TCP      VALUE 6.
78 TCP-NODELAY      VALUE 1.
78 EPOLL-CTL-ADD    VALUE 1.
78 EPOLL-CTL-MOD    VALUE 3.
78 MSG-NOSIGNAL     VALUE 16384.            *> a peer that is gone is an error, not SIGPIPE
78 E-INTR           VALUE 4.
78 E-AGAIN          VALUE 11.
78 SYS-RECVFROM     VALUE 45.               *> recvfrom, sendto and epoll_wait go through
78 SYS-SENDTO       VALUE 44.               *> syscall(): glibc's own wrappers add a
78 SYS-EPOLL-WAIT   VALUE 232.              *> cancellation point, ~20 instructions each

*> ── Sizes ───────────────────────────────────────────────────────────────────
78 MAX-FDS          VALUE 65536.            *> a process's connections, by descriptor
78 MAX-EVENTS       VALUE 512.              *> epoll events taken in one wait
78 RBUF-CAP         VALUE 16384.            *> a request, head and body, fits in this
78 WBUF-ROOM        VALUE 65536.            *> answers past this go out before the next:
                                            *> WBUF keeps 32 KiB beyond it, more than the
                                            *> longest answer to a 16 KiB request
78 MAX-ITEMS        VALUE 4096.             *> Accept-Additions items in a request
78 MAX-AA           VALUE 16.               *> Accept-Additions lines in a request

*> ── Calls ───────────────────────────────────────────────────────────────────
01 CALL-RESULT         USAGE POINTER.       *> what a CALL returns, all 64 bits of it
01 CALL-RESULT-PARTS REDEFINES CALL-RESULT.
   05 RESULT           BINARY-LONG.         *> the low half: the C function's int
   05 FILLER           BINARY-LONG.
01 ERRNO-PTR           USAGE POINTER.

*> ── The listener ────────────────────────────────────────────────────────────
01 LISTEN-ADDR.                             *> struct sockaddr_in: 0.0.0.0:8080
   05 LA-FAMILY        BINARY-SHORT UNSIGNED VALUE 2.
   05 LA-PORT          PIC 9(4) COMP VALUE 8080.     *> COMP is big-endian: network order
   05 LA-ADDR          PIC X(4) VALUE LOW-VALUES.
   05 FILLER           PIC X(8) VALUE LOW-VALUES.
01 LISTEN-FD           BINARY-LONG.
01 EPOLL-FD            BINARY-LONG.
01 INT-ONE             BINARY-LONG VALUE 1.          *> setsockopt's "on"
01 ONE                 BINARY-LONG VALUE 1.          *> a loop's start: a MOVE of a
                                            *> literal would go through libcob

*> ── The workers ─────────────────────────────────────────────────────────────
01 WORKERS             BINARY-LONG VALUE 0.
01 WORKERS-SHOWN       PIC Z(4)9.
01 FORKED              BINARY-LONG.
01 CHILD-PID           BINARY-LONG VALUE 1.
01 CPU-MASK            PIC X(128).          *> cpu_set_t: 1,024 CPUs
01 MASK-I              BINARY-LONG.
01 MASK-BYTE           BINARY-LONG.
01 MASK-BIT            BINARY-LONG.

*> ── Events ──────────────────────────────────────────────────────────────────
*> struct epoll_event is packed on x86-64: the event mask, then 64 bits of data, of
*> which the low half - the first four bytes - carries the descriptor.
01 IN-EVENT.                                *> wake when the descriptor can be read
   05 FILLER           BINARY-LONG UNSIGNED VALUE 1.     *> EPOLLIN
   05 IN-EVENT-FD      BINARY-LONG.
   05 FILLER           BINARY-LONG VALUE 0.
01 OUT-EVENT.                               *> wake when it can be written
   05 FILLER           BINARY-LONG UNSIGNED VALUE 4.     *> EPOLLOUT
   05 OUT-EVENT-FD     BINARY-LONG.
   05 FILLER           BINARY-LONG VALUE 0.
01 EVENT-LIST.
   05 EV OCCURS 512 TIMES.
      10 EV-MASK       BINARY-LONG UNSIGNED.
      10 EV-FD         BINARY-LONG.
      10 EV-PAD        BINARY-LONG.
01 EVENT-COUNT         BINARY-LONG.
01 EVENT-I             BINARY-LONG.

*> ── Connections, by descriptor ──────────────────────────────────────────────
01 CONN-TABLE.
   05 CONN OCCURS 65536 TIMES.
      10 C-HOLD        USAGE POINTER.       *> its HOLD-AREA, allocated on first need
      10 C-IN-LEN      BINARY-LONG.         *> the start of a request still coming
      10 C-OUT-LEN     BINARY-LONG.         *> answers the socket has not taken yet
      10 C-OUT-OFF     BINARY-LONG.         *> how many of them it has taken since
      10 C-CLOSING     PIC X.               *> Y: close once the answers are out
01 SOCK                BINARY-LONG.         *> the connection at hand
01 CX                  BINARY-LONG.         *> its row in CONN-TABLE: SOCK + 1
01 NEW-SOCK            BINARY-LONG.
01 HOLD-SIZE           BINARY-LONG VALUE 114688.     *> HOLD-AREA's size

*> ── Reading and answering ───────────────────────────────────────────────────
*> RBUF holds what was read, and one byte more: an LF, put after the last byte read,
*> stops every scan for the end of a line, so a scan needs no other test to stay in
*> RBUF. Whether the LF it found is that one is asked once, after the scan.
01 RBUF                PIC X(16400).
01 RLEN                BINARY-LONG.
01 RLEN-END            BINARY-LONG.         *> RLEN + 1: where the scans' stop is
01 RPOS                BINARY-LONG.         *> where the next request starts
01 WBUF                PIC X(98304).
01 WLEN                BINARY-LONG.
01 SENT                BINARY-LONG.
01 IO-LEN              BINARY-LONG.
01 KEEP-LEN            BINARY-LONG.
01 BLOCKED             PIC X.               *> Y: the socket took only part of the answers
01 DEAD                PIC X.               *> Y: the connection failed
01 CLOSE-AFTER         PIC X.               *> Y: close once this read's answers are out

*> ── The request at hand ─────────────────────────────────────────────────────
01 R-STATE             PIC X.               *> C: all here, I: not all here yet
01 R-STATUS            BINARY-LONG.         *> 0, or the error to answer it with (S-...)
01 R-CLOSE             PIC X.               *> Y: close the connection after answering
01 R-KEEP              PIC X.               *> Y: Connection: keep-alive
01 R-HTTP10            PIC X.               *> Y: HTTP/1.0
01 R-CODED             PIC X.               *> Y: a Transfer-Encoding
01 R-BREW              PIC X.               *> Y: the method is BREW or POST
01 R-CT-OK             PIC X.               *> Y: a coffee pot's Content-Type
01 R-LEN               BINARY-LONG.         *> its length, head and body
01 R-TARGET-POS        BINARY-LONG.
01 R-TARGET-LEN        BINARY-LONG.
01 R-BODY-POS          BINARY-LONG.
01 R-BODY-LEN          BINARY-LONG.         *> Content-Length; -1 when there is none
01 R-AA-COUNT          BINARY-LONG.         *> Accept-Additions lines

*> ── Scanning ────────────────────────────────────────────────────────────────
01 P                   BINARY-LONG.         *> where the parser is
01 Q                   BINARY-LONG.
01 S                   BINARY-LONG.
01 NAME-AT             BINARY-LONG.
01 NAME-LEN            BINARY-LONG.
01 FIELD-LEN           BINARY-LONG.
01 VALUE-AT            BINARY-LONG.
01 VALUE-END           BINARY-LONG.
01 HEADER-NAME         PIC X(17).
01 HEADER-VALUE        PIC X(64).
01 TALLY-N             BINARY-LONG.
01 NUM-TEXT            PIC X(9).
01 NUM-DIGITS REDEFINES NUM-TEXT PIC 9(9).
01 NUM-VAL             BINARY-LONG.
01 CH-X                PIC X.
01 CH-N REDEFINES CH-X BINARY-CHAR UNSIGNED. *> a byte's code
01 CR-CHAR             PIC X VALUE X"0D".
01 LF-CHAR             PIC X VALUE X"0A".
01 UPPER-LETTERS       PIC X(26) VALUE "ABCDEFGHIJKLMNOPQRSTUVWXYZ".
01 LOWER-LETTERS       PIC X(26) VALUE "abcdefghijklmnopqrstuvwxyz".

*> ── The pot ─────────────────────────────────────────────────────────────────
*> RFC 2324, section 2.2.2.1: the additions, in the RFC's order; the last four are the
*> alcohol. A name is found by its length and first letter (READ-NAME).
01 MENU-LIST.
   05 FILLER PIC X(13) VALUE "Cream".
   05 FILLER PIC X(13) VALUE "Half-and-half".
   05 FILLER PIC X(13) VALUE "Whole-milk".
   05 FILLER PIC X(13) VALUE "Part-Skim".
   05 FILLER PIC X(13) VALUE "Skim".
   05 FILLER PIC X(13) VALUE "Non-Dairy".
   05 FILLER PIC X(13) VALUE "Vanilla".
   05 FILLER PIC X(13) VALUE "Almond".
   05 FILLER PIC X(13) VALUE "Raspberry".
   05 FILLER PIC X(13) VALUE "Chocolate".
   05 FILLER PIC X(13) VALUE "Whisky".
   05 FILLER PIC X(13) VALUE "Rum".
   05 FILLER PIC X(13) VALUE "Kahlua".
   05 FILLER PIC X(13) VALUE "Aquavit".
01 MENU-TABLE REDEFINES MENU-LIST.
   05 MENU-NAME        PIC X(13) OCCURS 14 TIMES.
01 MENU-ALCOHOL-LIST   PIC X(14) VALUE "NNNNNNNNNNYYYY".
01 MENU-INFO.
   05 MENU-LEN         BINARY-LONG OCCURS 14 TIMES.
01 MENU-I              BINARY-LONG.

01 POT-KIND            PIC X.               *> T: the teapot, C: a coffee pot, N: no pot
01 TARGET-END          BINARY-LONG.
01 PATH-AT             BINARY-LONG.
01 PATH-LEN            BINARY-LONG.
01 SCHEME-SIZE         BINARY-LONG.
01 SCHEME-FOUND        PIC X.

*> the additions asked for, in order, and those that go in the cup, in pouring order.
*> A weight is two numbers: the digits before the point, and the first nine after it.
01 ITEM-TABLE.
   05 IT OCCURS 4096 TIMES.
      10 IT-MENU       BINARY-LONG.
      10 IT-QI         BINARY-LONG.
      10 IT-QF         BINARY-LONG.
01 IT-COUNT            BINARY-LONG.
01 CUP-TABLE.
   05 CUP OCCURS 4096 TIMES.
      10 CUP-MENU      BINARY-LONG.
      10 CUP-QI        BINARY-LONG.
      10 CUP-QF        BINARY-LONG.
01 CUP-COUNT           BINARY-LONG.
01 CUP-J               BINARY-LONG.
01 ITEM-I              BINARY-LONG.
01 OFF-MENU            PIC X.               *> Y: a name that is not on the menu
01 BAD-WEIGHT          PIC X.               *> Y: a q that is not a number
01 ITEM-MENU           BINARY-LONG.
01 ITEM-QI             BINARY-LONG.
01 ITEM-QF             BINARY-LONG.
01 W-NEGATIVE          PIC X.
01 DIGITS-AT           BINARY-LONG.
01 INT-LEN             BINARY-LONG.
01 FRAC-LEN            BINARY-LONG.
01 FRAC-TEXT           PIC X(9).
01 FRAC-DIGITS REDEFINES FRAC-TEXT PIC 9(9).
*> a first decimal's worth, in billionths: the usual weight has one decimal
01 TENTHS-LIST.
   05 FILLER BINARY-LONG VALUE 0.
   05 FILLER BINARY-LONG VALUE 100000000.
   05 FILLER BINARY-LONG VALUE 200000000.
   05 FILLER BINARY-LONG VALUE 300000000.
   05 FILLER BINARY-LONG VALUE 400000000.
   05 FILLER BINARY-LONG VALUE 500000000.
   05 FILLER BINARY-LONG VALUE 600000000.
   05 FILLER BINARY-LONG VALUE 700000000.
   05 FILLER BINARY-LONG VALUE 800000000.
   05 FILLER BINARY-LONG VALUE 900000000.
01 TENTHS-TABLE REDEFINES TENTHS-LIST.
   05 TENTHS           BINARY-LONG OCCURS 10 TIMES.

*> ── The answer ──────────────────────────────────────────────────────────────
*> the status lines of the errors, by their number in STATUS-TABLE
78 S-BAD-REQUEST        VALUE 1.
78 S-NOT-FOUND          VALUE 2.
78 S-NOT-ALLOWED        VALUE 3.
78 S-TOO-LARGE          VALUE 4.
78 S-UNSUPPORTED-TYPE   VALUE 5.
78 S-HEAD-TOO-LARGE     VALUE 6.
78 S-NOT-IMPLEMENTED    VALUE 7.
78 S-BAD-VERSION        VALUE 8.
01 STATUS-LIST.
   05 FILLER PIC X(36) VALUE "400 Bad Request".
   05 FILLER PIC X(36) VALUE "404 Not Found".
   05 FILLER PIC X(36) VALUE "405 Method Not Allowed".
   05 FILLER PIC X(36) VALUE "413 Content Too Large".
   05 FILLER PIC X(36) VALUE "415 Unsupported Media Type".
   05 FILLER PIC X(36) VALUE "431 Request Header Fields Too Large".
   05 FILLER PIC X(36) VALUE "501 Not Implemented".
   05 FILLER PIC X(36) VALUE "505 HTTP Version Not Supported".
01 STATUS-TABLE REDEFINES STATUS-LIST.
   05 STATUS-TEXT      PIC X(36) OCCURS 8 TIMES.
01 STATUS-INFO.
   05 STATUS-SIZE      BINARY-LONG OCCURS 8 TIMES.
01 STATUS-I            BINARY-LONG.

*> The answers' heads, to the Content-Length's digits: the status line and the headers
*> every answer of its kind carries. The body and its length are the request's own.
01 HEAD-OK-NO          PIC X(69) VALUE "HTTP/1.1 200 OK" & X"0D0A"
                        & "Content-Type: text/plain" & X"0D0A"
                        & "Safe: no" & X"0D0A" & "Content-Length: ".
01 HEAD-OK-AWAKE       PIC X(80) VALUE "HTTP/1.1 200 OK" & X"0D0A"
                        & "Content-Type: text/plain" & X"0D0A"
                        & "Safe: if-user-awake" & X"0D0A" & "Content-Length: ".
01 HEAD-TEAPOT         PIC X(69) VALUE "HTTP/1.1 418 I'm a teapot" & X"0D0A"
                        & "Content-Type: text/plain" & X"0D0A" & "Content-Length: ".
01 HEAD-MENU           PIC X(71) VALUE "HTTP/1.1 406 Not Acceptable" & X"0D0A"
                        & "Content-Type: text/plain" & X"0D0A" & "Content-Length: ".
*> the same in parts, for an answer with a Connection header, or an error's
01 HTTP-VERSION        PIC X(9)  VALUE "HTTP/1.1 ".
01 STATUS-OK           PIC X(6)  VALUE "200 OK".
01 STATUS-TEAPOT       PIC X(16) VALUE "418 I'm a teapot".
01 STATUS-MENU         PIC X(18) VALUE "406 Not Acceptable".
01 CRLF                PIC X(2)  VALUE X"0D0A".
01 TYPE-LINE           PIC X(26) VALUE "Content-Type: text/plain" & X"0D0A".
01 SAFE-NO-LINE        PIC X(10) VALUE "Safe: no" & X"0D0A".
01 SAFE-AWAKE-LINE     PIC X(21) VALUE "Safe: if-user-awake" & X"0D0A".
01 ALLOW-LINE          PIC X(19) VALUE "Allow: BREW, POST" & X"0D0A".
01 CLOSE-LINE          PIC X(19) VALUE "Connection: close" & X"0D0A".
01 KEEP-ALIVE-LINE     PIC X(24) VALUE "Connection: keep-alive" & X"0D0A".
01 LENGTH-NAME         PIC X(16) VALUE "Content-Length: ".
01 HEAD-END            PIC X(4)  VALUE X"0D0A0D0A".
01 BODY-TEAPOT         PIC X(15) VALUE "short and stout".
01 BODY-BLACK          PIC X(5)  VALUE "black".
01 BODY-STOPPED        PIC X(7)  VALUE "stopped".
01 COMMA-SPACE         PIC X(2)  VALUE ", ".
01 DIGIT-CHARS         PIC X(10) VALUE "0123456789".

01 A-KIND              PIC X.               *> O: 200, T: 418, M: 406, E: R-STATUS
01 A-SAFE              PIC X.               *> N: Safe: no, A: Safe: if-user-awake
01 BODY-BUF            PIC X(32768).
01 BODY-LEN            BINARY-LONG.
01 W                   BINARY-LONG.         *> where the answer is being written
01 N                   BINARY-LONG.
01 D-THOUSANDS         BINARY-LONG.
01 D-HUNDREDS          BINARY-LONG.
01 D-TENS              BINARY-LONG.
01 D-TEN-THOUSANDS     BINARY-LONG.

LINKAGE SECTION.
01 SYS-ERRNO           BINARY-LONG.
*> what a connection keeps between events: the start of a request still coming, and
*> answers the socket has not taken yet
01 HOLD-AREA.
   05 HOLD-IN          PIC X(16384).
   05 HOLD-OUT         PIC X(98304).

PROCEDURE DIVISION.
MAIN-LINE.
    PERFORM SET-UP-TABLES
    PERFORM COUNT-WORKERS
    PERFORM START-WORKERS
    PERFORM OPEN-LISTENER
    PERFORM EVENT-LOOP
    STOP RUN.

SET-UP-TABLES.
    *> the names' lengths, counted once
    PERFORM VARYING MENU-I FROM 1 BY 1 UNTIL MENU-I > 14
        MOVE FUNCTION LENGTH(FUNCTION TRIM(MENU-NAME(MENU-I) TRAILING))
          TO MENU-LEN(MENU-I)
    END-PERFORM
    PERFORM VARYING STATUS-I FROM 1 BY 1 UNTIL STATUS-I > 8
        MOVE FUNCTION LENGTH(FUNCTION TRIM(STATUS-TEXT(STATUS-I) TRAILING))
          TO STATUS-SIZE(STATUS-I)
    END-PERFORM.

COUNT-WORKERS.
    *> a worker for every CPU this process may run on: the container's cpuset
    MOVE LOW-VALUES TO CPU-MASK
    CALL "sched_getaffinity" USING BY VALUE 0 BY VALUE 128 BY REFERENCE CPU-MASK
        RETURNING CALL-RESULT
    MOVE 0 TO WORKERS
    PERFORM VARYING MASK-I FROM 1 BY 1 UNTIL MASK-I > 128
        COMPUTE MASK-BYTE = FUNCTION ORD(CPU-MASK(MASK-I:1)) - 1
        PERFORM UNTIL MASK-BYTE = 0
            DIVIDE MASK-BYTE BY 2 GIVING MASK-BYTE REMAINDER MASK-BIT
            ADD MASK-BIT TO WORKERS
        END-PERFORM
    END-PERFORM
    IF WORKERS < 1
        MOVE 1 TO WORKERS
    END-IF.

START-WORKERS.
    *> fork the other workers; this process serves as well
    MOVE 1 TO FORKED
    PERFORM UNTIL FORKED >= WORKERS
        CALL "fork" RETURNING CHILD-PID
        IF CHILD-PID = 0
            EXIT PERFORM                        *> a child: off to serve
        END-IF
        IF CHILD-PID < 0
            DISPLAY "pot: fork failed" UPON SYSERR
            EXIT PERFORM
        END-IF
        ADD 1 TO FORKED
    END-PERFORM
    IF CHILD-PID NOT = 0
        MOVE FORKED TO WORKERS-SHOWN
        DISPLAY "pot: " FUNCTION TRIM(WORKERS-SHOWN) " processes on :8080" UPON SYSERR
    END-IF.

OPEN-LISTENER.
    *> A connection accepted from the listener starts with the listener's options, so
    *> TCP_NODELAY is set once, here, and not on every connection. (Socket buffers of a
    *> fixed size, set here too, measured slower on the bench host than the kernel's own
    *> tuning: the receive buffer's by 1.6%.)
    CALL "__errno_location" RETURNING ERRNO-PTR
    SET ADDRESS OF SYS-ERRNO TO ERRNO-PTR
    CALL "socket" USING BY VALUE AF-INET BY VALUE SOCK-STREAM-NB BY VALUE 0
        RETURNING CALL-RESULT
    MOVE RESULT TO LISTEN-FD
    IF LISTEN-FD < 0
        DISPLAY "pot: socket failed, errno " SYS-ERRNO UPON SYSERR
        MOVE 1 TO RETURN-CODE
        STOP RUN
    END-IF
    CALL "setsockopt" USING BY VALUE LISTEN-FD BY VALUE SOL-SOCKET BY VALUE SO-REUSEADDR
        BY REFERENCE INT-ONE BY VALUE 4 RETURNING CALL-RESULT
    CALL "setsockopt" USING BY VALUE LISTEN-FD BY VALUE SOL-SOCKET BY VALUE SO-REUSEPORT
        BY REFERENCE INT-ONE BY VALUE 4 RETURNING CALL-RESULT
    CALL "setsockopt" USING BY VALUE LISTEN-FD BY VALUE IPPROTO-TCP BY VALUE TCP-NODELAY
        BY REFERENCE INT-ONE BY VALUE 4 RETURNING CALL-RESULT
    CALL "bind" USING BY VALUE LISTEN-FD BY REFERENCE LISTEN-ADDR BY VALUE 16
        RETURNING CALL-RESULT
    IF RESULT < 0
        DISPLAY "pot: bind to :8080 failed, errno " SYS-ERRNO UPON SYSERR
        MOVE 1 TO RETURN-CODE
        STOP RUN
    END-IF
    CALL "listen" USING BY VALUE LISTEN-FD BY VALUE 65535 RETURNING CALL-RESULT
    IF RESULT < 0
        DISPLAY "pot: listen failed, errno " SYS-ERRNO UPON SYSERR
        MOVE 1 TO RETURN-CODE
        STOP RUN
    END-IF
    CALL "epoll_create1" USING BY VALUE 0 RETURNING CALL-RESULT
    MOVE RESULT TO EPOLL-FD
    MOVE LISTEN-FD TO IN-EVENT-FD
    CALL "epoll_ctl" USING BY VALUE EPOLL-FD BY VALUE EPOLL-CTL-ADD BY VALUE LISTEN-FD
        BY REFERENCE IN-EVENT RETURNING CALL-RESULT.

EVENT-LOOP.
    PERFORM FOREVER
        CALL "syscall" USING BY VALUE SYS-EPOLL-WAIT BY VALUE EPOLL-FD
            BY REFERENCE EVENT-LIST BY VALUE MAX-EVENTS BY VALUE -1 RETURNING CALL-RESULT
        MOVE RESULT TO EVENT-COUNT
        PERFORM VARYING EVENT-I FROM ONE BY 1 UNTIL EVENT-I > EVENT-COUNT
            MOVE EV-FD(EVENT-I) TO SOCK
            IF SOCK = LISTEN-FD
                PERFORM ACCEPT-CONNECTIONS
            ELSE
                MOVE SOCK TO CX
                ADD 1 TO CX
                IF C-OUT-LEN(CX) > 0
                    PERFORM SEND-HELD
                ELSE
                    PERFORM READ-REQUESTS
                END-IF
            END-IF
        END-PERFORM
    END-PERFORM.

ACCEPT-CONNECTIONS.
    *> a connection waiting, into the epoll set, to be read when data comes. One per
    *> event: the listener is level-triggered, so the next wait reports any other, and
    *> no accept4 is spent learning that none is left.
    CALL "accept4" USING BY VALUE LISTEN-FD BY VALUE 0 BY VALUE 0
        BY VALUE SOCK-NONBLOCK RETURNING CALL-RESULT
    MOVE RESULT TO NEW-SOCK
    IF NEW-SOCK < 0
        EXIT PARAGRAPH
    END-IF
    IF NEW-SOCK >= MAX-FDS
        CALL "close" USING BY VALUE NEW-SOCK RETURNING CALL-RESULT
        EXIT PARAGRAPH
    END-IF
    MOVE NEW-SOCK TO IN-EVENT-FD
    CALL "epoll_ctl" USING BY VALUE EPOLL-FD BY VALUE EPOLL-CTL-ADD BY VALUE NEW-SOCK
        BY REFERENCE IN-EVENT RETURNING CALL-RESULT.

READ-REQUESTS.
    *> read what came, behind the start of a request kept from the last read
    MOVE C-IN-LEN(CX) TO RLEN
    IF RLEN > 0
        SET ADDRESS OF HOLD-AREA TO C-HOLD(CX)
        MOVE HOLD-IN(1:RLEN) TO RBUF(1:RLEN)
    END-IF
    MOVE ZERO TO IO-LEN
    ADD RBUF-CAP TO IO-LEN
    SUBTRACT RLEN FROM IO-LEN
    CALL "syscall" USING BY VALUE SYS-RECVFROM BY VALUE SOCK BY REFERENCE RBUF(RLEN + 1:)
        BY VALUE IO-LEN BY VALUE 0 BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
    IF RESULT <= 0
        IF RESULT < 0 AND (SYS-ERRNO = E-AGAIN OR SYS-ERRNO = E-INTR)
            EXIT PARAGRAPH                      *> nothing after all: the kept bytes stay
        END-IF
        PERFORM CLOSE-CONNECTION                *> the peer closed, or the connection failed
        EXIT PARAGRAPH
    END-IF
    ADD RESULT TO RLEN
    MOVE RLEN TO RLEN-END
    ADD 1 TO RLEN-END
    MOVE LF-CHAR TO RBUF(RLEN-END:1)            *> the scans' stop
    MOVE ZERO TO C-IN-LEN(CX)
    MOVE ZERO TO RPOS
    ADD 1 TO RPOS
    PERFORM ANSWER-REQUESTS.

ANSWER-REQUESTS.
    *> answer every whole request in RBUF(RPOS:), in order, and keep the start of one
    *> that is not all here yet for the next read
    MOVE ZERO TO WLEN
    MOVE 'N' TO BLOCKED DEAD CLOSE-AFTER
    PERFORM UNTIL RPOS > RLEN
        IF WLEN > WBUF-ROOM
            PERFORM SEND-ANSWERS
            IF BLOCKED = 'Y' OR DEAD = 'Y'
                EXIT PERFORM
            END-IF
        END-IF
        PERFORM PARSE-REQUEST
        IF R-STATE = 'I'
            EXIT PERFORM
        END-IF
        PERFORM ANSWER-REQUEST
        ADD R-LEN TO RPOS
        IF R-CLOSE = 'Y'
            MOVE 'Y' TO CLOSE-AFTER
            EXIT PERFORM
        END-IF
    END-PERFORM
    IF DEAD = 'Y'
        PERFORM CLOSE-CONNECTION
        EXIT PARAGRAPH
    END-IF
    IF CLOSE-AFTER = 'N' AND RPOS <= RLEN
        MOVE RLEN TO KEEP-LEN
        SUBTRACT RPOS FROM KEEP-LEN
        ADD 1 TO KEEP-LEN
        PERFORM ENSURE-HOLD
        MOVE RBUF(RPOS:KEEP-LEN) TO HOLD-IN(1:KEEP-LEN)
        MOVE KEEP-LEN TO C-IN-LEN(CX)
    END-IF
    IF BLOCKED = 'N' AND WLEN > 0
        PERFORM SEND-ANSWERS
    END-IF
    EVALUATE TRUE
        WHEN DEAD = 'Y'
            PERFORM CLOSE-CONNECTION
        WHEN CLOSE-AFTER = 'Y' AND BLOCKED = 'Y'
            MOVE 'Y' TO C-CLOSING(CX)           *> closed once the answers are out
        WHEN CLOSE-AFTER = 'Y'
            PERFORM CLOSE-CONNECTION
    END-EVALUATE.

SEND-ANSWERS.
    *> send WBUF(1:WLEN); what the socket does not take now is kept, and the
    *> connection waits to be writable instead of being read
    MOVE ZERO TO SENT
    PERFORM UNTIL SENT >= WLEN
        MOVE WLEN TO IO-LEN
        SUBTRACT SENT FROM IO-LEN
        CALL "syscall" USING BY VALUE SYS-SENDTO BY VALUE SOCK BY REFERENCE WBUF(SENT + 1:)
            BY VALUE IO-LEN BY VALUE MSG-NOSIGNAL BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
        EVALUATE TRUE
            WHEN RESULT > 0
                ADD RESULT TO SENT
            WHEN RESULT < 0 AND SYS-ERRNO = E-INTR
                CONTINUE
            WHEN RESULT = 0 OR SYS-ERRNO = E-AGAIN
                PERFORM HOLD-ANSWERS
                EXIT PERFORM
            WHEN OTHER
                MOVE 'Y' TO DEAD
                EXIT PERFORM
        END-EVALUATE
    END-PERFORM
    MOVE ZERO TO WLEN.

HOLD-ANSWERS.
    MOVE WLEN TO KEEP-LEN
    SUBTRACT SENT FROM KEEP-LEN
    PERFORM ENSURE-HOLD
    MOVE WBUF(SENT + 1:KEEP-LEN) TO HOLD-OUT(1:KEEP-LEN)
    MOVE KEEP-LEN TO C-OUT-LEN(CX)
    MOVE ZERO TO C-OUT-OFF(CX)
    MOVE 'Y' TO BLOCKED
    MOVE SOCK TO OUT-EVENT-FD
    CALL "epoll_ctl" USING BY VALUE EPOLL-FD BY VALUE EPOLL-CTL-MOD BY VALUE SOCK
        BY REFERENCE OUT-EVENT RETURNING CALL-RESULT.

SEND-HELD.
    *> the connection is writable again: send what it kept, then read it again
    SET ADDRESS OF HOLD-AREA TO C-HOLD(CX)
    PERFORM UNTIL C-OUT-OFF(CX) >= C-OUT-LEN(CX)
        MOVE C-OUT-LEN(CX) TO IO-LEN
        SUBTRACT C-OUT-OFF(CX) FROM IO-LEN
        CALL "syscall" USING BY VALUE SYS-SENDTO BY VALUE SOCK
            BY REFERENCE HOLD-OUT(C-OUT-OFF(CX) + 1:) BY VALUE IO-LEN BY VALUE MSG-NOSIGNAL
            BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
        EVALUATE TRUE
            WHEN RESULT > 0
                ADD RESULT TO C-OUT-OFF(CX)
            WHEN RESULT < 0 AND SYS-ERRNO = E-INTR
                CONTINUE
            WHEN RESULT = 0 OR SYS-ERRNO = E-AGAIN
                EXIT PARAGRAPH                  *> still full: wait for the next event
            WHEN OTHER
                PERFORM CLOSE-CONNECTION
                EXIT PARAGRAPH
        END-EVALUATE
    END-PERFORM
    MOVE ZERO TO C-OUT-LEN(CX) C-OUT-OFF(CX)
    IF C-CLOSING(CX) = 'Y'
        PERFORM CLOSE-CONNECTION
        EXIT PARAGRAPH
    END-IF
    MOVE SOCK TO IN-EVENT-FD
    CALL "epoll_ctl" USING BY VALUE EPOLL-FD BY VALUE EPOLL-CTL-MOD BY VALUE SOCK
        BY REFERENCE IN-EVENT RETURNING CALL-RESULT
    *> requests that were read but not answered yet
    IF C-IN-LEN(CX) > 0
        MOVE C-IN-LEN(CX) TO RLEN
        MOVE HOLD-IN(1:RLEN) TO RBUF(1:RLEN)
        MOVE RLEN TO RLEN-END
        ADD 1 TO RLEN-END
        MOVE LF-CHAR TO RBUF(RLEN-END:1)
        MOVE ZERO TO C-IN-LEN(CX)
        MOVE ZERO TO RPOS
        ADD 1 TO RPOS
        PERFORM ANSWER-REQUESTS
    END-IF.

ENSURE-HOLD.
    IF C-HOLD(CX) = NULL
        ALLOCATE HOLD-SIZE CHARACTERS RETURNING C-HOLD(CX)
    END-IF
    SET ADDRESS OF HOLD-AREA TO C-HOLD(CX).

CLOSE-CONNECTION.
    CALL "close" USING BY VALUE SOCK RETURNING CALL-RESULT
    IF C-HOLD(CX) NOT = NULL
        FREE C-HOLD(CX)
        SET C-HOLD(CX) TO NULL
    END-IF
    MOVE ZERO TO C-IN-LEN(CX) C-OUT-LEN(CX) C-OUT-OFF(CX)
    MOVE 'N' TO C-CLOSING(CX).

*> ── HTTP/1.1 ────────────────────────────────────────────────────────────────
*> A request is read in one pass, left to right. The parser asks first for what a
*> request usually holds, in the case it is usually written in - "BREW ", "Host:",
*> "Content-Type:", ... - and takes anything else the long way: a header name in any
*> case, OWS anywhere the RFC allows it, an LF without its CR.

PARSE-REQUEST.
    *> Is a whole request at RBUF(RPOS:)? R-STATE I: not yet. C: yes, R-LEN bytes of
    *> it, with R-STATUS 0 or the error to answer it with. A request that cannot be
    *> framed is answered at once, and its connection closed.
    MOVE 'I' TO R-STATE
    MOVE ZERO TO R-STATUS R-LEN R-AA-COUNT IT-COUNT
    MOVE ZERO TO R-BODY-LEN
    SUBTRACT 1 FROM R-BODY-LEN
    MOVE 'N' TO R-CLOSE R-KEEP R-HTTP10 R-CODED R-BREW R-CT-OK OFF-MENU BAD-WEIGHT
    *> empty lines before a request line are skipped
    IF RBUF(RPOS:1) = X"0D" OR RBUF(RPOS:1) = X"0A"
        PERFORM UNTIL RPOS > RLEN
            IF RBUF(RPOS:1) NOT = X"0D" AND RBUF(RPOS:1) NOT = X"0A"
                EXIT PERFORM
            END-IF
            ADD 1 TO RPOS
        END-PERFORM
        IF RPOS > RLEN
            EXIT PARAGRAPH
        END-IF
    END-IF
    MOVE RPOS TO P
    *> the method
    IF RBUF(P:5) = "BREW " OR RBUF(P:5) = "POST "
        MOVE 'Y' TO R-BREW
        ADD 5 TO P
    ELSE
        PERFORM UNTIL RBUF(P:1) = SPACE OR RBUF(P:1) = X"0A"
            ADD 1 TO P
        END-PERFORM
        IF P > RLEN
            PERFORM CHECK-HEAD-SIZE
            EXIT PARAGRAPH
        END-IF
        IF RBUF(P:1) = X"0A" OR P = RPOS
            PERFORM REFUSE-BAD-REQUEST
            EXIT PARAGRAPH
        END-IF
        ADD 1 TO P
    END-IF
    *> the target. /pot- and digits, the usual, tell the pot on the way; any other
    *> target is left to FIND-POT (POT-KIND U).
    MOVE P TO R-TARGET-POS
    MOVE 'U' TO POT-KIND
    IF RBUF(P:5) = "/pot-"
        ADD 5 TO P
        MOVE P TO Q                             *> where the digits start
        MOVE 'T' TO POT-KIND
        PERFORM UNTIL RBUF(P:1) < "0" OR RBUF(P:1) > "9"
            IF RBUF(P:1) NOT = "0"
                MOVE 'C' TO POT-KIND            *> the teapot is every digit 0
            END-IF
            ADD 1 TO P
        END-PERFORM
        IF P = Q OR RBUF(P:1) NOT = SPACE
            MOVE 'U' TO POT-KIND
        END-IF
    END-IF
    PERFORM UNTIL RBUF(P:1) = SPACE OR RBUF(P:1) = X"0A"
        ADD 1 TO P
    END-PERFORM
    IF P > RLEN
        PERFORM CHECK-HEAD-SIZE
        EXIT PARAGRAPH
    END-IF
    MOVE P TO R-TARGET-LEN
    SUBTRACT R-TARGET-POS FROM R-TARGET-LEN
    IF RBUF(P:1) = X"0A" OR R-TARGET-LEN = 0
        PERFORM REFUSE-BAD-REQUEST
        EXIT PARAGRAPH
    END-IF
    ADD 1 TO P
    *> the version, and the line's end
    EVALUATE TRUE
        WHEN RBUF(P:10) = "HTTP/1.1" & X"0D0A"
            ADD 10 TO P
        WHEN RBUF(P:10) = "HTTP/1.0" & X"0D0A"
            MOVE 'Y' TO R-HTTP10
            ADD 10 TO P
        WHEN OTHER
            PERFORM READ-VERSION
            IF R-STATE = 'C' OR P > RLEN
                EXIT PARAGRAPH
            END-IF
    END-EVALUATE
    IF P > RLEN-END
        *> the LF of the CR LF was the scans' stop: the line is not all here
        PERFORM CHECK-HEAD-SIZE
        EXIT PARAGRAPH
    END-IF
    *> the header lines, to the empty one
    PERFORM FOREVER
        EVALUATE RBUF(P:1)
            WHEN "H"
                IF RBUF(P:5) = "Host:"
                    *> the value does not matter: to the line's end, four bytes a
                    *> step (the bytes past the scans' stop are in RBUF too)
                    ADD 5 TO P
                    PERFORM UNTIL RBUF(P:1) = X"0A" OR RBUF(P + 1:1) = X"0A"
                                  OR RBUF(P + 2:1) = X"0A" OR RBUF(P + 3:1) = X"0A"
                        ADD 4 TO P
                    END-PERFORM
                    PERFORM UNTIL RBUF(P:1) = X"0A"
                        ADD 1 TO P
                    END-PERFORM
                    ADD 1 TO P
                ELSE
                    PERFORM READ-HEADER
                END-IF
            WHEN "C"
                EVALUATE TRUE
                    WHEN RBUF(P:13) = "Content-Type:"
                        ADD 13 TO P
                        PERFORM TAKE-CONTENT-TYPE
                    WHEN RBUF(P:15) = "Content-Length:"
                        ADD 15 TO P
                        PERFORM TAKE-CONTENT-LENGTH
                    WHEN OTHER
                        PERFORM READ-HEADER
                END-EVALUATE
            WHEN "A"
                IF RBUF(P:17) = "Accept-Additions:"
                    ADD 17 TO P
                    PERFORM TAKE-ADDITIONS
                ELSE
                    PERFORM READ-HEADER
                END-IF
            WHEN X"0D"
                IF RBUF(P + 1:1) NOT = X"0A"
                    PERFORM REFUSE-BAD-REQUEST
                    EXIT PARAGRAPH
                END-IF
                ADD 2 TO P
                EXIT PERFORM
            WHEN X"0A"
                ADD 1 TO P
                EXIT PERFORM
            WHEN OTHER
                PERFORM READ-HEADER
        END-EVALUATE
        IF R-STATE = 'C'
            EXIT PARAGRAPH                      *> refused
        END-IF
        IF P > RLEN-END
            PERFORM CHECK-HEAD-SIZE
            EXIT PARAGRAPH
        END-IF
    END-PERFORM
    IF P > RLEN-END
        PERFORM CHECK-HEAD-SIZE
        EXIT PARAGRAPH
    END-IF
    IF R-CODED = 'Y'
        MOVE S-NOT-IMPLEMENTED TO R-STATUS      *> no chunked bodies here
        PERFORM REFUSE-REQUEST
        EXIT PARAGRAPH
    END-IF
    *> the body: Content-Length bytes
    IF R-BODY-LEN < 0
        MOVE ZERO TO R-BODY-LEN
    END-IF
    MOVE P TO R-BODY-POS
    MOVE P TO R-LEN
    ADD R-BODY-LEN TO R-LEN
    SUBTRACT RPOS FROM R-LEN                    *> head and body
    MOVE R-BODY-POS TO Q
    ADD R-BODY-LEN TO Q                         *> one past the body's last byte
    IF Q > RLEN-END
        IF R-LEN > RBUF-CAP
            MOVE S-TOO-LARGE TO R-STATUS
            PERFORM REFUSE-REQUEST
        END-IF
        EXIT PARAGRAPH                          *> the rest of the body is still coming
    END-IF
    IF R-HTTP10 = 'Y' AND R-KEEP = 'N'
        MOVE 'Y' TO R-CLOSE
    END-IF
    MOVE 'C' TO R-STATE.

READ-VERSION.
    *> the version the long way: exactly 8 bytes, then CR LF or LF. P is left past the
    *> line; R-STATE is C when the request is refused.
    MOVE P TO Q
    PERFORM UNTIL RBUF(Q:1) = X"0A"
        ADD 1 TO Q
    END-PERFORM
    IF Q > RLEN
        PERFORM CHECK-HEAD-SIZE
        MOVE Q TO P
        EXIT PARAGRAPH
    END-IF
    MOVE Q TO VALUE-END                         *> the LF; a CR before it is not content
    IF VALUE-END > P
        IF RBUF(VALUE-END - 1:1) = X"0D"
            SUBTRACT 1 FROM VALUE-END
        END-IF
    END-IF
    MOVE VALUE-END TO FIELD-LEN
    SUBTRACT P FROM FIELD-LEN
    EVALUATE TRUE
        WHEN FIELD-LEN NOT = 8
            PERFORM REFUSE-BAD-REQUEST
        WHEN RBUF(P:8) = "HTTP/1.1"
            CONTINUE
        WHEN RBUF(P:8) = "HTTP/1.0"
            MOVE 'Y' TO R-HTTP10
        WHEN RBUF(P:5) = "HTTP/"
            MOVE S-BAD-VERSION TO R-STATUS
            PERFORM REFUSE-REQUEST
        WHEN OTHER
            PERFORM REFUSE-BAD-REQUEST
    END-EVALUATE
    MOVE Q TO P
    ADD 1 TO P.

CHECK-HEAD-SIZE.
    *> the head has not all come: wait for more, unless it fills the buffer already
    MOVE 'I' TO R-STATE
    IF RPOS = 1 AND RLEN >= RBUF-CAP
        MOVE S-HEAD-TOO-LARGE TO R-STATUS
        PERFORM REFUSE-REQUEST
    END-IF.

REFUSE-BAD-REQUEST.
    MOVE S-BAD-REQUEST TO R-STATUS
    PERFORM REFUSE-REQUEST.

REFUSE-REQUEST.
    MOVE 'C' TO R-STATE
    MOVE ZERO TO R-LEN
    MOVE 'Y' TO R-CLOSE.

SKIP-LINE.
    *> past the end of the line at P: its LF, which may be the scans' stop
    PERFORM UNTIL RBUF(P:1) = X"0A"
        ADD 1 TO P
    END-PERFORM
    ADD 1 TO P.

READ-HEADER.
    *> any header the long way: name ":" OWS value OWS, the name in any case
    MOVE P TO NAME-AT
    PERFORM UNTIL RBUF(P:1) = ":" OR RBUF(P:1) = X"0A"
        ADD 1 TO P
    END-PERFORM
    IF P > RLEN
        ADD 1 TO P                              *> not all here
        EXIT PARAGRAPH
    END-IF
    MOVE P TO NAME-LEN
    SUBTRACT NAME-AT FROM NAME-LEN
    IF RBUF(P:1) = X"0A" OR NAME-LEN = 0
        PERFORM REFUSE-BAD-REQUEST
        EXIT PARAGRAPH
    END-IF
    ADD 1 TO P
    IF NAME-LEN > 17
        PERFORM SKIP-LINE
        EXIT PARAGRAPH
    END-IF
    MOVE RBUF(NAME-AT:NAME-LEN) TO HEADER-NAME
    INSPECT HEADER-NAME CONVERTING UPPER-LETTERS TO LOWER-LETTERS
    EVALUATE TRUE
        WHEN NAME-LEN = 12 AND HEADER-NAME = "content-type"
            PERFORM TAKE-CONTENT-TYPE
        WHEN NAME-LEN = 14 AND HEADER-NAME = "content-length"
            PERFORM TAKE-CONTENT-LENGTH
        WHEN NAME-LEN = 16 AND HEADER-NAME = "accept-additions"
            PERFORM TAKE-ADDITIONS
        WHEN NAME-LEN = 10 AND HEADER-NAME = "connection"
            PERFORM TAKE-CONNECTION
        WHEN NAME-LEN = 17 AND HEADER-NAME = "transfer-encoding"
            MOVE 'Y' TO R-CODED
            PERFORM SKIP-LINE
        WHEN OTHER
            PERFORM SKIP-LINE
    END-EVALUATE.

READ-VALUE.
    *> the value at P, to its line's end: VALUE-AT and VALUE-END, OWS around it left out;
    *> P is left past the line
    PERFORM UNTIL RBUF(P:1) NOT = SPACE AND RBUF(P:1) NOT = X"09"
        ADD 1 TO P
    END-PERFORM
    MOVE P TO VALUE-AT
    PERFORM UNTIL RBUF(P:1) = X"0A"
        ADD 1 TO P
    END-PERFORM
    MOVE P TO VALUE-END
    ADD 1 TO P
    PERFORM UNTIL VALUE-END <= VALUE-AT
        IF RBUF(VALUE-END - 1:1) NOT = SPACE AND RBUF(VALUE-END - 1:1) NOT = X"09"
           AND RBUF(VALUE-END - 1:1) NOT = X"0D"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM VALUE-END
    END-PERFORM.

TAKE-CONTENT-TYPE.
    *> message/coffeepot or application/coffee-pot-command, in any case, parameters aside
    PERFORM UNTIL RBUF(P:1) NOT = SPACE
        ADD 1 TO P
    END-PERFORM
    EVALUATE TRUE
        WHEN RBUF(P:19) = "message/coffeepot" & X"0D0A"
            MOVE 'Y' TO R-CT-OK
            ADD 19 TO P
            EXIT PARAGRAPH
        WHEN RBUF(P:32) = "application/coffee-pot-command" & X"0D0A"
            MOVE 'Y' TO R-CT-OK
            ADD 32 TO P
            EXIT PARAGRAPH
    END-EVALUATE
    PERFORM READ-VALUE
    MOVE 'N' TO R-CT-OK
    MOVE VALUE-AT TO Q
    PERFORM UNTIL Q >= VALUE-END OR RBUF(Q:1) = ";"
        ADD 1 TO Q
    END-PERFORM
    PERFORM UNTIL Q <= VALUE-AT
        IF RBUF(Q - 1:1) NOT = SPACE AND RBUF(Q - 1:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM Q
    END-PERFORM
    MOVE Q TO FIELD-LEN
    SUBTRACT VALUE-AT FROM FIELD-LEN
    IF FIELD-LEN = 17 OR FIELD-LEN = 30
        MOVE SPACES TO HEADER-VALUE
        MOVE RBUF(VALUE-AT:FIELD-LEN) TO HEADER-VALUE
        INSPECT HEADER-VALUE CONVERTING UPPER-LETTERS TO LOWER-LETTERS
        IF HEADER-VALUE = "message/coffeepot"
           OR HEADER-VALUE = "application/coffee-pot-command"
            MOVE 'Y' TO R-CT-OK
        END-IF
    END-IF.

TAKE-CONTENT-LENGTH.
    *> 1 to 9 digits, and the same number when it comes twice
    PERFORM UNTIL RBUF(P:1) NOT = SPACE
        ADD 1 TO P
    END-PERFORM
    IF RBUF(P:1) >= "0" AND RBUF(P:1) <= "9" AND RBUF(P + 1:2) = X"0D0A"
        MOVE RBUF(P:1) TO CH-X                  *> one digit, the usual
        MOVE ZERO TO NUM-VAL
        ADD CH-N TO NUM-VAL
        SUBTRACT 48 FROM NUM-VAL
        ADD 3 TO P
    ELSE
        PERFORM READ-VALUE
        IF P > RLEN-END
            EXIT PARAGRAPH                      *> not all here: read again later
        END-IF
        MOVE VALUE-END TO FIELD-LEN
        SUBTRACT VALUE-AT FROM FIELD-LEN
        IF FIELD-LEN < 1 OR FIELD-LEN > 9
            PERFORM REFUSE-BAD-REQUEST
            EXIT PARAGRAPH
        END-IF
        PERFORM VARYING Q FROM VALUE-AT BY 1 UNTIL Q >= VALUE-END
            IF RBUF(Q:1) < "0" OR RBUF(Q:1) > "9"
                PERFORM REFUSE-BAD-REQUEST
                EXIT PARAGRAPH
            END-IF
        END-PERFORM
        MOVE ALL "0" TO NUM-TEXT
        MOVE RBUF(VALUE-AT:FIELD-LEN) TO NUM-TEXT(10 - FIELD-LEN:FIELD-LEN)
        MOVE ZERO TO NUM-VAL
        ADD NUM-DIGITS TO NUM-VAL
    END-IF
    IF R-BODY-LEN >= 0 AND R-BODY-LEN NOT = NUM-VAL
        PERFORM REFUSE-BAD-REQUEST
        EXIT PARAGRAPH
    END-IF
    MOVE NUM-VAL TO R-BODY-LEN.

TAKE-CONNECTION.
    PERFORM READ-VALUE
    MOVE VALUE-END TO FIELD-LEN
    SUBTRACT VALUE-AT FROM FIELD-LEN
    IF FIELD-LEN > 64
        MOVE 64 TO FIELD-LEN
    END-IF
    MOVE SPACES TO HEADER-VALUE
    IF FIELD-LEN > 0
        MOVE RBUF(VALUE-AT:FIELD-LEN) TO HEADER-VALUE
        INSPECT HEADER-VALUE CONVERTING UPPER-LETTERS TO LOWER-LETTERS
    END-IF
    MOVE ZERO TO TALLY-N
    INSPECT HEADER-VALUE TALLYING TALLY-N FOR ALL "close"
    IF TALLY-N > 0
        MOVE 'Y' TO R-CLOSE
    END-IF
    MOVE ZERO TO TALLY-N
    INSPECT HEADER-VALUE TALLYING TALLY-N FOR ALL "keep-alive"
    IF TALLY-N > 0
        MOVE 'Y' TO R-KEEP
    END-IF.

*> ── Accept-Additions ────────────────────────────────────────────────────────
*> Read where it stands, item by item: a name, then ;-separated parameters, of which q is
*> the weight. What the items mean is asked later, once the pot is known: the teapot
*> answers whatever they are.

TAKE-ADDITIONS.
    IF R-AA-COUNT >= MAX-AA
        MOVE S-HEAD-TOO-LARGE TO R-STATUS
        PERFORM REFUSE-REQUEST
        EXIT PARAGRAPH
    END-IF
    ADD 1 TO R-AA-COUNT
    PERFORM FOREVER
        PERFORM UNTIL RBUF(P:1) NOT = SPACE AND RBUF(P:1) NOT = X"09"
            ADD 1 TO P
        END-PERFORM
        EVALUATE RBUF(P:1)
            WHEN ","
                ADD 1 TO P                      *> an empty item
            WHEN X"0D"
                IF RBUF(P + 1:1) NOT = X"0A"
                    PERFORM REFUSE-BAD-REQUEST
                    EXIT PARAGRAPH
                END-IF
                ADD 2 TO P
                EXIT PERFORM
            WHEN X"0A"
                ADD 1 TO P
                EXIT PERFORM
            WHEN OTHER
                PERFORM READ-ITEM
                IF R-STATE = 'C'
                    EXIT PARAGRAPH
                END-IF
        END-EVALUATE
    END-PERFORM.

READ-ITEM.
    *> one item at P: its name runs to ";" or "," or the line's end, OWS at its end
    *> left out. P is left at the "," or the line's end after it.
    MOVE P TO NAME-AT
    *> a name on the menu, the usual, is found by its first letter, and holds when
    *> what follows it, past OWS, ends the name
    PERFORM GUESS-ADDITION
    IF ITEM-MENU > 0
        MOVE NAME-AT TO P
        ADD MENU-LEN(ITEM-MENU) TO P
        PERFORM UNTIL RBUF(P:1) NOT = SPACE AND RBUF(P:1) NOT = X"09"
            ADD 1 TO P
        END-PERFORM
        IF RBUF(P:1) NOT = ";" AND RBUF(P:1) NOT = "," AND RBUF(P:1) NOT = X"0D"
           AND RBUF(P:1) NOT = X"0A"
            MOVE ZERO TO ITEM-MENU
            MOVE NAME-AT TO P
        END-IF
    END-IF
    IF ITEM-MENU = 0
        *> the long way: to the name's end, then the menu by the name's length
        PERFORM UNTIL RBUF(P:1) = ";" OR RBUF(P:1) = "," OR RBUF(P:1) = X"0D"
                      OR RBUF(P:1) = X"0A"
            ADD 1 TO P
        END-PERFORM
        MOVE P TO Q
        PERFORM UNTIL Q <= NAME-AT
            IF RBUF(Q - 1:1) NOT = SPACE AND RBUF(Q - 1:1) NOT = X"09"
                EXIT PERFORM
            END-IF
            SUBTRACT 1 FROM Q
        END-PERFORM
        MOVE Q TO NAME-LEN
        SUBTRACT NAME-AT FROM NAME-LEN
        PERFORM FIND-ADDITION
        IF ITEM-MENU = 0
            MOVE 'Y' TO OFF-MENU
        END-IF
    END-IF
    *> its parameters
    MOVE ZERO TO ITEM-QF
    MOVE ZERO TO ITEM-QI
    ADD 1 TO ITEM-QI                            *> q is 1 when left out
    PERFORM UNTIL RBUF(P:1) NOT = ";"
        ADD 1 TO P
        PERFORM READ-PARAMETER
    END-PERFORM
    IF ITEM-MENU > 0 AND IT-COUNT < MAX-ITEMS
        ADD 1 TO IT-COUNT
        MOVE ITEM-MENU TO IT-MENU(IT-COUNT)
        MOVE ITEM-QI TO IT-QI(IT-COUNT)
        MOVE ITEM-QF TO IT-QF(IT-COUNT)
    END-IF.

GUESS-ADDITION.
    *> the menu's name that RBUF(NAME-AT:) starts with, by its first letter: ITEM-MENU,
    *> or 0. Whether the name ends there is READ-ITEM's to ask.
    MOVE ZERO TO ITEM-MENU
    EVALUATE RBUF(NAME-AT:1)
        WHEN "C"
            EVALUATE TRUE
                WHEN RBUF(NAME-AT:5) = "Cream"
                    ADD 1 TO ITEM-MENU
                WHEN RBUF(NAME-AT:9) = "Chocolate"
                    ADD 10 TO ITEM-MENU
            END-EVALUATE
        WHEN "H"
            IF RBUF(NAME-AT:13) = "Half-and-half"
                ADD 2 TO ITEM-MENU
            END-IF
        WHEN "W"
            EVALUATE TRUE
                WHEN RBUF(NAME-AT:10) = "Whole-milk"
                    ADD 3 TO ITEM-MENU
                WHEN RBUF(NAME-AT:6) = "Whisky"
                    ADD 11 TO ITEM-MENU
            END-EVALUATE
        WHEN "P"
            IF RBUF(NAME-AT:9) = "Part-Skim"
                ADD 4 TO ITEM-MENU
            END-IF
        WHEN "S"
            IF RBUF(NAME-AT:4) = "Skim"
                ADD 5 TO ITEM-MENU
            END-IF
        WHEN "N"
            IF RBUF(NAME-AT:9) = "Non-Dairy"
                ADD 6 TO ITEM-MENU
            END-IF
        WHEN "V"
            IF RBUF(NAME-AT:7) = "Vanilla"
                ADD 7 TO ITEM-MENU
            END-IF
        WHEN "A"
            EVALUATE TRUE
                WHEN RBUF(NAME-AT:6) = "Almond"
                    ADD 8 TO ITEM-MENU
                WHEN RBUF(NAME-AT:7) = "Aquavit"
                    ADD 14 TO ITEM-MENU
            END-EVALUATE
        WHEN "R"
            EVALUATE TRUE
                WHEN RBUF(NAME-AT:9) = "Raspberry"
                    ADD 9 TO ITEM-MENU
                WHEN RBUF(NAME-AT:3) = "Rum"
                    ADD 12 TO ITEM-MENU
            END-EVALUATE
        WHEN "K"
            IF RBUF(NAME-AT:6) = "Kahlua"
                ADD 13 TO ITEM-MENU
            END-IF
    END-EVALUATE.

FIND-ADDITION.
    *> RBUF(NAME-AT:NAME-LEN) on the menu, in its case: ITEM-MENU, or 0
    MOVE ZERO TO ITEM-MENU
    EVALUATE NAME-LEN
        WHEN 3
            IF RBUF(NAME-AT:3) = "Rum"
                ADD 12 TO ITEM-MENU
            END-IF
        WHEN 4
            IF RBUF(NAME-AT:4) = "Skim"
                ADD 5 TO ITEM-MENU
            END-IF
        WHEN 5
            IF RBUF(NAME-AT:5) = "Cream"
                ADD 1 TO ITEM-MENU
            END-IF
        WHEN 6
            EVALUATE TRUE
                WHEN RBUF(NAME-AT:6) = "Almond"
                    ADD 8 TO ITEM-MENU
                WHEN RBUF(NAME-AT:6) = "Whisky"
                    ADD 11 TO ITEM-MENU
                WHEN RBUF(NAME-AT:6) = "Kahlua"
                    ADD 13 TO ITEM-MENU
            END-EVALUATE
        WHEN 7
            EVALUATE TRUE
                WHEN RBUF(NAME-AT:7) = "Vanilla"
                    ADD 7 TO ITEM-MENU
                WHEN RBUF(NAME-AT:7) = "Aquavit"
                    ADD 14 TO ITEM-MENU
            END-EVALUATE
        WHEN 9
            EVALUATE RBUF(NAME-AT:1)
                WHEN "P"
                    IF RBUF(NAME-AT:9) = "Part-Skim"
                        ADD 4 TO ITEM-MENU
                    END-IF
                WHEN "N"
                    IF RBUF(NAME-AT:9) = "Non-Dairy"
                        ADD 6 TO ITEM-MENU
                    END-IF
                WHEN "R"
                    IF RBUF(NAME-AT:9) = "Raspberry"
                        ADD 9 TO ITEM-MENU
                    END-IF
                WHEN "C"
                    IF RBUF(NAME-AT:9) = "Chocolate"
                        ADD 10 TO ITEM-MENU
                    END-IF
            END-EVALUATE
        WHEN 10
            IF RBUF(NAME-AT:10) = "Whole-milk"
                ADD 3 TO ITEM-MENU
            END-IF
        WHEN 13
            IF RBUF(NAME-AT:13) = "Half-and-half"
                ADD 2 TO ITEM-MENU
            END-IF
    END-EVALUATE.

READ-PARAMETER.
    *> one parameter at P, after its ";": key "=" value, OWS around both; q, in any
    *> case, is the weight, and any other key does not matter. P is left at the ";",
    *> "," or line's end after it.
    PERFORM UNTIL RBUF(P:1) NOT = SPACE AND RBUF(P:1) NOT = X"09"
        ADD 1 TO P
    END-PERFORM
    IF RBUF(P:1) = "q" OR RBUF(P:1) = "Q"
        MOVE P TO Q
        ADD 1 TO Q
        PERFORM UNTIL RBUF(Q:1) NOT = SPACE AND RBUF(Q:1) NOT = X"09"
            ADD 1 TO Q
        END-PERFORM
        EVALUATE RBUF(Q:1)
            WHEN "="
                ADD 1 TO Q
                MOVE Q TO P
                PERFORM READ-WEIGHT
                EXIT PARAGRAPH
            WHEN ";"
            WHEN ","
            WHEN X"0D"
            WHEN X"0A"
                MOVE 'Y' TO BAD-WEIGHT          *> a q with no value
                MOVE Q TO P
                EXIT PARAGRAPH
        END-EVALUATE
    END-IF
    *> another parameter: to the next ";", "," or the line's end
    PERFORM UNTIL RBUF(P:1) = ";" OR RBUF(P:1) = "," OR RBUF(P:1) = X"0D"
                  OR RBUF(P:1) = X"0A"
        ADD 1 TO P
    END-PERFORM.

READ-WEIGHT.
    *> at P, after OWS: [+|-] digits [. digits], with a digit somewhere, then OWS: as
    *> ITEM-QI and ITEM-QF, the digits before the point and the first nine after it in
    *> billionths. A weight below 0 is 0; either way the addition stays out of the cup.
    PERFORM UNTIL RBUF(P:1) NOT = SPACE AND RBUF(P:1) NOT = X"09"
        ADD 1 TO P
    END-PERFORM
    MOVE ZERO TO ITEM-QI ITEM-QF
    MOVE 'N' TO W-NEGATIVE
    *> the usual weights first: 0.d, 0, 1, followed by what may follow a parameter
    IF RBUF(P:2) = "0." AND RBUF(P + 2:1) >= "0" AND RBUF(P + 2:1) <= "9"
        IF RBUF(P + 3:1) = ";" OR RBUF(P + 3:1) = "," OR RBUF(P + 3:1) = X"0D"
           OR RBUF(P + 3:1) = SPACE
            MOVE RBUF(P + 2:1) TO CH-X
            MOVE TENTHS(CH-N - 47) TO ITEM-QF
            ADD 3 TO P
            PERFORM END-WEIGHT
            EXIT PARAGRAPH
        END-IF
    END-IF
    IF RBUF(P:1) = "-"
        MOVE 'Y' TO W-NEGATIVE
        ADD 1 TO P
    ELSE
        IF RBUF(P:1) = "+"
            ADD 1 TO P
        END-IF
    END-IF
    *> the digits before the point
    MOVE P TO DIGITS-AT
    PERFORM UNTIL RBUF(P:1) < "0" OR RBUF(P:1) > "9"
        ADD 1 TO P
    END-PERFORM
    MOVE P TO INT-LEN
    SUBTRACT DIGITS-AT FROM INT-LEN
    IF INT-LEN > 9
        MOVE 'Y' TO BAD-WEIGHT
        PERFORM SKIP-PARAMETER
        EXIT PARAGRAPH
    END-IF
    IF INT-LEN > 0
        MOVE ALL "0" TO NUM-TEXT
        MOVE RBUF(DIGITS-AT:INT-LEN) TO NUM-TEXT(10 - INT-LEN:INT-LEN)
        ADD NUM-DIGITS TO ITEM-QI
    END-IF
    *> the decimals, the first 9 of them
    MOVE ZERO TO FRAC-LEN
    IF RBUF(P:1) = "."
        ADD 1 TO P
        MOVE P TO DIGITS-AT
        PERFORM UNTIL RBUF(P:1) < "0" OR RBUF(P:1) > "9"
            ADD 1 TO P
        END-PERFORM
        MOVE P TO FRAC-LEN
        SUBTRACT DIGITS-AT FROM FRAC-LEN
        IF FRAC-LEN > 0
            MOVE ALL "0" TO FRAC-TEXT
            IF FRAC-LEN > 9
                MOVE RBUF(DIGITS-AT:9) TO FRAC-TEXT
            ELSE
                MOVE RBUF(DIGITS-AT:FRAC-LEN) TO FRAC-TEXT(1:FRAC-LEN)
            END-IF
            ADD FRAC-DIGITS TO ITEM-QF
        END-IF
    END-IF
    IF INT-LEN = 0 AND FRAC-LEN = 0
        MOVE 'Y' TO BAD-WEIGHT
        PERFORM SKIP-PARAMETER
        EXIT PARAGRAPH
    END-IF
    IF W-NEGATIVE = 'Y'
        MOVE ZERO TO ITEM-QI ITEM-QF
    END-IF
    PERFORM END-WEIGHT.

END-WEIGHT.
    *> after a weight: OWS, then the parameter's end; anything else makes it no number
    PERFORM UNTIL RBUF(P:1) NOT = SPACE AND RBUF(P:1) NOT = X"09"
        ADD 1 TO P
    END-PERFORM
    IF RBUF(P:1) NOT = ";" AND RBUF(P:1) NOT = "," AND RBUF(P:1) NOT = X"0D"
       AND RBUF(P:1) NOT = X"0A"
        MOVE 'Y' TO BAD-WEIGHT
        PERFORM SKIP-PARAMETER
    END-IF.

SKIP-PARAMETER.
    PERFORM UNTIL RBUF(P:1) = ";" OR RBUF(P:1) = "," OR RBUF(P:1) = X"0D"
                  OR RBUF(P:1) = X"0A"
        ADD 1 TO P
    END-PERFORM.

*> ── HTCPCP ──────────────────────────────────────────────────────────────────

ANSWER-REQUEST.
    IF R-STATUS NOT = 0
        PERFORM ANSWER-ERROR
        EXIT PARAGRAPH
    END-IF
    IF POT-KIND = 'U'
        PERFORM FIND-POT
    END-IF
    EVALUATE TRUE
        WHEN POT-KIND = 'N'
            MOVE S-NOT-FOUND TO R-STATUS
            PERFORM ANSWER-ERROR
        WHEN POT-KIND = 'T'
            PERFORM ANSWER-TEAPOT               *> whatever else it asks for
        WHEN R-BREW = 'N'
            MOVE S-NOT-ALLOWED TO R-STATUS
            PERFORM ANSWER-ERROR
        WHEN R-CT-OK = 'N'
            MOVE S-UNSUPPORTED-TYPE TO R-STATUS
            PERFORM ANSWER-ERROR
        WHEN OFF-MENU = 'Y'
            PERFORM ANSWER-MENU
        WHEN BAD-WEIGHT = 'Y'
            MOVE S-BAD-REQUEST TO R-STATUS
            PERFORM ANSWER-ERROR
        WHEN R-BODY-LEN = 5 AND RBUF(R-BODY-POS:5) = "start"
            PERFORM POUR-CUP
            PERFORM ANSWER-OK
        WHEN R-BODY-LEN = 4 AND RBUF(R-BODY-POS:4) = "stop"
            MOVE BODY-STOPPED TO BODY-BUF(1:7)
            MOVE ZERO TO BODY-LEN
            ADD 7 TO BODY-LEN
            PERFORM ANSWER-OK
        WHEN OTHER
            MOVE S-BAD-REQUEST TO R-STATUS       *> the body is start or stop
            PERFORM ANSWER-ERROR
    END-EVALUATE.

FIND-POT.
    *> the pot a target names: /pot-N, or <coffee-scheme>://<host>/pot-N
    MOVE 'N' TO POT-KIND
    MOVE R-TARGET-POS TO TARGET-END
    ADD R-TARGET-LEN TO TARGET-END
    IF RBUF(R-TARGET-POS:1) = "/"
        MOVE R-TARGET-POS TO PATH-AT
    ELSE
        *> the scheme runs to the first ":", which "//" follows
        MOVE R-TARGET-POS TO Q
        PERFORM UNTIL Q >= TARGET-END OR RBUF(Q:1) = ":"
            ADD 1 TO Q
        END-PERFORM
        MOVE Q TO S                             *> where the "//" ends
        ADD 2 TO S
        IF S >= TARGET-END
            EXIT PARAGRAPH
        END-IF
        IF RBUF(Q + 1:2) NOT = "//"
            EXIT PARAGRAPH
        END-IF
        MOVE Q TO SCHEME-SIZE
        SUBTRACT R-TARGET-POS FROM SCHEME-SIZE
        PERFORM FIND-SCHEME
        IF SCHEME-FOUND = 'N'
            EXIT PARAGRAPH
        END-IF
        *> the path starts at the first "/" after the host
        ADD 3 TO Q
        PERFORM UNTIL Q >= TARGET-END OR RBUF(Q:1) = "/"
            ADD 1 TO Q
        END-PERFORM
        IF Q >= TARGET-END
            EXIT PARAGRAPH
        END-IF
        MOVE Q TO PATH-AT
    END-IF
    MOVE TARGET-END TO PATH-LEN
    SUBTRACT PATH-AT FROM PATH-LEN
    *> /pot- and digits: the teapot when every digit is 0
    IF PATH-LEN < 6
        EXIT PARAGRAPH
    END-IF
    IF RBUF(PATH-AT:5) NOT = "/pot-"
        EXIT PARAGRAPH
    END-IF
    MOVE 'T' TO POT-KIND
    MOVE PATH-AT TO Q
    ADD 5 TO Q
    PERFORM UNTIL Q >= TARGET-END
        IF RBUF(Q:1) < "0" OR RBUF(Q:1) > "9"
            MOVE 'N' TO POT-KIND
            EXIT PARAGRAPH
        END-IF
        IF RBUF(Q:1) NOT = "0"
            MOVE 'C' TO POT-KIND
        END-IF
        ADD 1 TO Q
    END-PERFORM.

FIND-SCHEME.
    *> RFC 2324, section 3: the coffee URI schemes, byte for byte, mistakes included.
    *> RBUF(R-TARGET-POS:SCHEME-SIZE) among them, by its length: SCHEME-FOUND.
    MOVE 'N' TO SCHEME-FOUND
    EVALUATE SCHEME-SIZE
        WHEN 4
            IF RBUF(R-TARGET-POS:4) = "kafe" OR RBUF(R-TARGET-POS:4) = "kava"
               OR RBUF(R-TARGET-POS:4) = "kafo" OR RBUF(R-TARGET-POS:4) = "kohv"
                MOVE 'Y' TO SCHEME-FOUND
            END-IF
        WHEN 5
            IF RBUF(R-TARGET-POS:5) = "kahva" OR RBUF(R-TARGET-POS:5) = "kaffe"
               OR RBUF(R-TARGET-POS:5) = "kahvi"
                MOVE 'Y' TO SCHEME-FOUND
            END-IF
        WHEN 6
            IF RBUF(R-TARGET-POS:6) = "koffie" OR RBUF(R-TARGET-POS:6) = "akeita"
               OR RBUF(R-TARGET-POS:6) = "koffee" OR RBUF(R-TARGET-POS:6) = "coffee"
                MOVE 'Y' TO SCHEME-FOUND
            END-IF
        WHEN 8
            IF RBUF(R-TARGET-POS:8) = "%4Baffee"
                MOVE 'Y' TO SCHEME-FOUND
            END-IF
        WHEN 9
            IF RBUF(R-TARGET-POS:9) = "caf%C3%E8" OR RBUF(R-TARGET-POS:9) = "k%C3%A1va"
                MOVE 'Y' TO SCHEME-FOUND
            END-IF
        WHEN 15
            IF RBUF(R-TARGET-POS:15) = "q%C3%A6hv%C3%A6"
                MOVE 'Y' TO SCHEME-FOUND
            END-IF
        WHEN 18
            IF RBUF(R-TARGET-POS:18) = "%E5%92%96%E5%95%A1"
               OR RBUF(R-TARGET-POS:18) = "%EC%BB%A4%ED%94%BC"
                MOVE 'Y' TO SCHEME-FOUND
            END-IF
        WHEN 24
            IF RBUF(R-TARGET-POS:24) = "%D9%82%D9%87%D9%88%D8%A9"
               OR RBUF(R-TARGET-POS:24) = "%CE%BA%CE%B1%CF%86%CE%AD"
               OR RBUF(R-TARGET-POS:24) = "%D0%BA%D0%BE%D1%84%D0%B5"
                MOVE 'Y' TO SCHEME-FOUND
            END-IF
        WHEN 36
            IF RBUF(R-TARGET-POS:36) = "%E0%A4%95%E0%A5%8C%E0%A4%AB%E0%A5%80"
               OR RBUF(R-TARGET-POS:36) = "%E3%82%B3%E3%83%BC%E3%83%92%E3%83%BC"
               OR RBUF(R-TARGET-POS:36) = "%E0%B8%81%E0%B8%B2%E0%B9%81%E0%B8%9F"
                MOVE 'Y' TO SCHEME-FOUND
            END-IF
    END-EVALUATE.

POUR-CUP.
    *> the additions with a weight above 0, the heaviest first and equal weights in the
    *> order they were asked for - an insertion sort keeps that order - joined by ", "
    MOVE ZERO TO CUP-COUNT
    PERFORM VARYING ITEM-I FROM ONE BY 1 UNTIL ITEM-I > IT-COUNT
        IF IT-QI(ITEM-I) > 0 OR IT-QF(ITEM-I) > 0
            MOVE CUP-COUNT TO CUP-J
            PERFORM UNTIL CUP-J < 1
                IF CUP-QI(CUP-J) > IT-QI(ITEM-I)
                    EXIT PERFORM
                END-IF
                IF CUP-QI(CUP-J) = IT-QI(ITEM-I) AND CUP-QF(CUP-J) >= IT-QF(ITEM-I)
                    EXIT PERFORM
                END-IF
                MOVE CUP(CUP-J) TO CUP(CUP-J + 1)
                SUBTRACT 1 FROM CUP-J
            END-PERFORM
            MOVE IT(ITEM-I) TO CUP(CUP-J + 1)
            ADD 1 TO CUP-COUNT
        END-IF
    END-PERFORM
    IF CUP-COUNT = 0
        MOVE BODY-BLACK TO BODY-BUF(1:5)
        MOVE ZERO TO BODY-LEN
        ADD 5 TO BODY-LEN
        EXIT PARAGRAPH
    END-IF
    MOVE ZERO TO BODY-LEN
    PERFORM VARYING CUP-J FROM ONE BY 1 UNTIL CUP-J > CUP-COUNT
        IF CUP-J > 1
            MOVE COMMA-SPACE TO BODY-BUF(BODY-LEN + 1:2)
            ADD 2 TO BODY-LEN
        END-IF
        MOVE CUP-MENU(CUP-J) TO MENU-I
        MOVE MENU-NAME(MENU-I)(1:MENU-LEN(MENU-I))
          TO BODY-BUF(BODY-LEN + 1:MENU-LEN(MENU-I))
        ADD MENU-LEN(MENU-I) TO BODY-LEN
    END-PERFORM.

ANSWER-OK.
    *> 200, with Safe: no when an addition with alcohol has a weight above 0
    MOVE 'O' TO A-KIND
    MOVE 'A' TO A-SAFE
    PERFORM VARYING ITEM-I FROM ONE BY 1 UNTIL ITEM-I > IT-COUNT
        IF IT-MENU(ITEM-I) > 10
            IF IT-QI(ITEM-I) > 0 OR IT-QF(ITEM-I) > 0
                MOVE 'N' TO A-SAFE
                EXIT PERFORM
            END-IF
        END-IF
    END-PERFORM
    PERFORM WRITE-ANSWER.

ANSWER-TEAPOT.
    MOVE 'T' TO A-KIND
    MOVE BODY-TEAPOT TO BODY-BUF(1:15)
    MOVE ZERO TO BODY-LEN
    ADD 15 TO BODY-LEN
    PERFORM WRITE-ANSWER.

ANSWER-MENU.
    *> 406, and the menu in the RFC's order
    MOVE ZERO TO BODY-LEN
    PERFORM VARYING MENU-I FROM ONE BY 1 UNTIL MENU-I > 14
        IF MENU-I > 1
            MOVE COMMA-SPACE TO BODY-BUF(BODY-LEN + 1:2)
            ADD 2 TO BODY-LEN
        END-IF
        MOVE MENU-NAME(MENU-I)(1:MENU-LEN(MENU-I))
          TO BODY-BUF(BODY-LEN + 1:MENU-LEN(MENU-I))
        ADD MENU-LEN(MENU-I) TO BODY-LEN
    END-PERFORM
    MOVE 'M' TO A-KIND
    PERFORM WRITE-ANSWER.

ANSWER-ERROR.
    *> R-STATUS, with its reason phrase as the body
    MOVE 'E' TO A-KIND
    MOVE STATUS-SIZE(R-STATUS) TO BODY-LEN
    SUBTRACT 4 FROM BODY-LEN
    MOVE STATUS-TEXT(R-STATUS)(5:BODY-LEN) TO BODY-BUF(1:BODY-LEN)
    PERFORM WRITE-ANSWER.

WRITE-ANSWER.
    *> the status line and the headers, then the body, behind the answers already in WBUF
    MOVE WLEN TO W
    ADD 1 TO W
    IF A-KIND NOT = 'E' AND R-CLOSE = 'N' AND R-HTTP10 = 'N'
        *> the usual answers: their head in one piece
        EVALUATE TRUE
            WHEN A-KIND = 'T'
                MOVE HEAD-TEAPOT TO WBUF(W:LENGTH OF HEAD-TEAPOT)
                ADD LENGTH OF HEAD-TEAPOT TO W
            WHEN A-KIND = 'M'
                MOVE HEAD-MENU TO WBUF(W:LENGTH OF HEAD-MENU)
                ADD LENGTH OF HEAD-MENU TO W
            WHEN A-SAFE = 'N'
                MOVE HEAD-OK-NO TO WBUF(W:LENGTH OF HEAD-OK-NO)
                ADD LENGTH OF HEAD-OK-NO TO W
            WHEN OTHER
                MOVE HEAD-OK-AWAKE TO WBUF(W:LENGTH OF HEAD-OK-AWAKE)
                ADD LENGTH OF HEAD-OK-AWAKE TO W
        END-EVALUATE
    ELSE
        PERFORM WRITE-HEAD
    END-IF
    *> Content-Length, without leading zeros
    MOVE BODY-LEN TO N
    MOVE ZERO TO D-TEN-THOUSANDS D-THOUSANDS D-HUNDREDS D-TENS
    PERFORM UNTIL N < 10000
        SUBTRACT 10000 FROM N
        ADD 1 TO D-TEN-THOUSANDS
    END-PERFORM
    PERFORM UNTIL N < 1000
        SUBTRACT 1000 FROM N
        ADD 1 TO D-THOUSANDS
    END-PERFORM
    PERFORM UNTIL N < 100
        SUBTRACT 100 FROM N
        ADD 1 TO D-HUNDREDS
    END-PERFORM
    PERFORM UNTIL N < 10
        SUBTRACT 10 FROM N
        ADD 1 TO D-TENS
    END-PERFORM
    IF BODY-LEN >= 10000
        MOVE DIGIT-CHARS(D-TEN-THOUSANDS + 1:1) TO WBUF(W:1)
        ADD 1 TO W
    END-IF
    IF BODY-LEN >= 1000
        MOVE DIGIT-CHARS(D-THOUSANDS + 1:1) TO WBUF(W:1)
        ADD 1 TO W
    END-IF
    IF BODY-LEN >= 100
        MOVE DIGIT-CHARS(D-HUNDREDS + 1:1) TO WBUF(W:1)
        ADD 1 TO W
    END-IF
    IF BODY-LEN >= 10
        MOVE DIGIT-CHARS(D-TENS + 1:1) TO WBUF(W:1)
        ADD 1 TO W
    END-IF
    MOVE DIGIT-CHARS(N + 1:1) TO WBUF(W:1)
    ADD 1 TO W
    MOVE HEAD-END TO WBUF(W:4)
    ADD 4 TO W
    MOVE BODY-BUF(1:BODY-LEN) TO WBUF(W:BODY-LEN)
    ADD BODY-LEN TO W
    MOVE W TO WLEN
    SUBTRACT 1 FROM WLEN.

WRITE-HEAD.
    *> a head in parts: an error's, or one that carries a Connection header
    MOVE HTTP-VERSION TO WBUF(W:9)
    ADD 9 TO W
    EVALUATE A-KIND
        WHEN 'O'
            MOVE STATUS-OK TO WBUF(W:6)
            ADD 6 TO W
        WHEN 'T'
            MOVE STATUS-TEAPOT TO WBUF(W:16)
            ADD 16 TO W
        WHEN 'M'
            MOVE STATUS-MENU TO WBUF(W:18)
            ADD 18 TO W
        WHEN OTHER
            MOVE STATUS-TEXT(R-STATUS)(1:STATUS-SIZE(R-STATUS))
              TO WBUF(W:STATUS-SIZE(R-STATUS))
            ADD STATUS-SIZE(R-STATUS) TO W
    END-EVALUATE
    MOVE CRLF TO WBUF(W:2)
    ADD 2 TO W
    MOVE TYPE-LINE TO WBUF(W:26)
    ADD 26 TO W
    IF A-KIND = 'O'
        IF A-SAFE = 'N'
            MOVE SAFE-NO-LINE TO WBUF(W:10)
            ADD 10 TO W
        ELSE
            MOVE SAFE-AWAKE-LINE TO WBUF(W:21)
            ADD 21 TO W
        END-IF
    END-IF
    IF A-KIND = 'E' AND R-STATUS = S-NOT-ALLOWED
        MOVE ALLOW-LINE TO WBUF(W:19)
        ADD 19 TO W
    END-IF
    IF R-CLOSE = 'Y'
        MOVE CLOSE-LINE TO WBUF(W:19)
        ADD 19 TO W
    ELSE
        IF R-HTTP10 = 'Y'
            MOVE KEEP-ALIVE-LINE TO WBUF(W:24)
            ADD 24 TO W
        END-IF
    END-IF
    MOVE LENGTH-NAME TO WBUF(W:16)
    ADD 16 TO W.
