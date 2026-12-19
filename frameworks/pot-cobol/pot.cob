       >>SOURCE FORMAT FREE
*> pot - an HTCPCP (RFC 2324) coffee pot, for HttpArena's December Hackathon.
*>
*> COBOL from the socket up. The program CALLs the C library for the system calls -
*> socket, setsockopt, bind, listen, accept4, epoll, read, send, close, fork - and does
*> the rest itself: HTTP/1.1 with keep-alive and pipelining, then the pot's rules.
*>
*> One process per CPU the container may run on. Each opens its own listening socket on
*> port 8080 with SO_REUSEPORT, so that the kernel spreads new connections over them,
*> and runs its own epoll loop over the connections it accepted.
*>
*> GnuCOBOL compiles COMPUTE, MULTIPLY and DIVIDE, and a MOVE of a numeric literal, to
*> calls into libcob's decimal arithmetic (GMP); ADD, SUBTRACT, a MOVE between binary
*> items, MOVE ZERO and SET on an index become plain C. What runs for every request
*> keeps to the second kind, and reads numbers as text: a weight is 18 digits, which
*> compare as text the way they compare as numbers.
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

*> ── Sizes ───────────────────────────────────────────────────────────────────
78 MAX-FDS          VALUE 65536.            *> a process's connections, by descriptor
78 MAX-EVENTS       VALUE 512.              *> epoll events taken in one wait
78 RBUF-CAP         VALUE 16384.            *> a request, head and body, fits in this
78 WBUF-ROOM        VALUE 65536.            *> answers past this go out before the next:
                                            *> WBUF keeps 32 KiB beyond it, more than the
                                            *> longest answer to a 16 KiB request
78 MAX-ITEMS        VALUE 4096.             *> Accept-Additions items in a request
78 MAX-AA           VALUE 16.               *> Accept-Additions lines in a request

*> ── The listener ────────────────────────────────────────────────────────────
01 LISTEN-ADDR.                             *> struct sockaddr_in: 0.0.0.0:8080
   05 LA-FAMILY        BINARY-SHORT UNSIGNED VALUE 2.
   05 LA-PORT          PIC 9(4) COMP VALUE 8080.     *> COMP is big-endian: network order
   05 LA-ADDR          PIC X(4) VALUE LOW-VALUES.
   05 FILLER           PIC X(8) VALUE LOW-VALUES.
01 LISTEN-FD           BINARY-LONG.
01 EPOLL-FD            BINARY-LONG.
01 INT-ONE             BINARY-LONG VALUE 1.          *> setsockopt's "on"
01 NO-ADDR             USAGE POINTER VALUE NULL.
01 ERRNO-PTR           USAGE POINTER.
01 RC                  BINARY-LONG.
01 ONE                 BINARY-LONG VALUE 1.
01 MINUS-ONE           BINARY-LONG VALUE -1.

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
01 RBUF                PIC X(16384).
01 RLEN                BINARY-LONG.
01 RPOS                BINARY-LONG.         *> where the next request starts
01 WBUF                PIC X(98304).
01 WLEN                BINARY-LONG.
01 W-PTR               BINARY-LONG.
01 SENT                BINARY-LONG.
01 IO-LEN              BINARY-LONG.
01 IO-RESULT           BINARY-LONG.
01 KEEP-LEN            BINARY-LONG.
01 BLOCKED             PIC X.               *> Y: the socket took only part of the answers
01 DEAD                PIC X.               *> Y: the connection failed
01 CLOSE-AFTER         PIC X.               *> Y: close once this read's answers are out

*> ── The request at hand ─────────────────────────────────────────────────────
01 R-STATE             PIC X.               *> C: all here, I: not all here yet
01 R-STATUS            USAGE INDEX.         *> 0, or the error to answer it with (S-...)
01 R-CLOSE             PIC X.               *> Y: close the connection after answering
01 R-KEEP              PIC X.               *> Y: Connection: keep-alive
01 R-HTTP10            PIC X.               *> Y: HTTP/1.0
01 R-CODED             PIC X.               *> Y: a Transfer-Encoding
01 R-LEN               BINARY-LONG.         *> its length, head and body
01 R-LAST              BINARY-LONG.         *> its last byte
01 R-METHOD-POS        BINARY-LONG.
01 R-METHOD-LEN        BINARY-LONG.
01 R-TARGET-POS        BINARY-LONG.
01 R-TARGET-LEN        BINARY-LONG.
01 R-CT-POS            BINARY-LONG.         *> the Content-Type value
01 R-CT-LEN            BINARY-LONG.
01 R-BODY-POS          BINARY-LONG.
01 R-BODY-LEN          BINARY-LONG.         *> Content-Length; -1 when there is none
01 R-AA-COUNT          BINARY-LONG.         *> the Accept-Additions values
01 R-AA-TABLE.
   05 R-AA OCCURS 16 TIMES.
      10 R-AA-POS      BINARY-LONG.
      10 R-AA-LEN      BINARY-LONG.

*> ── Scanning ────────────────────────────────────────────────────────────────
01 SCAN                BINARY-LONG.
01 LINE-AT             BINARY-LONG.         *> a line's first byte
01 LINE-END            BINARY-LONG.         *> one past its content: CR LF are not content
01 LINE-LF             BINARY-LONG.         *> its LF; 0 when that has not come yet
01 VALUE-AT            BINARY-LONG.
01 VALUE-END           BINARY-LONG.
01 NAME-LEN            BINARY-LONG.
01 FIELD-LEN           BINARY-LONG.
01 HEADER-VALUE        PIC X(64).
01 TALLY-N             BINARY-LONG.
01 NUM-TEXT            PIC X(9).
01 NUM-DIGITS REDEFINES NUM-TEXT PIC 9(9).
01 NUM-VAL             BINARY-LONG.

*> ── The pot ─────────────────────────────────────────────────────────────────
*> RFC 2324, section 2.2.2.1: the additions, in the RFC's order; the last four are the
*> alcohol.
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

*> RFC 2324, section 3: the coffee URI schemes, byte for byte, mistakes included
01 SCHEME-LIST.
   05 FILLER PIC X(36) VALUE "koffie".
   05 FILLER PIC X(36) VALUE "q%C3%A6hv%C3%A6".
   05 FILLER PIC X(36) VALUE "%D9%82%D9%87%D9%88%D8%A9".
   05 FILLER PIC X(36) VALUE "akeita".
   05 FILLER PIC X(36) VALUE "koffee".
   05 FILLER PIC X(36) VALUE "kahva".
   05 FILLER PIC X(36) VALUE "kafe".
   05 FILLER PIC X(36) VALUE "caf%C3%E8".
   05 FILLER PIC X(36) VALUE "%E5%92%96%E5%95%A1".
   05 FILLER PIC X(36) VALUE "kava".
   05 FILLER PIC X(36) VALUE "k%C3%A1va".
   05 FILLER PIC X(36) VALUE "kaffe".
   05 FILLER PIC X(36) VALUE "coffee".
   05 FILLER PIC X(36) VALUE "kafo".
   05 FILLER PIC X(36) VALUE "kohv".
   05 FILLER PIC X(36) VALUE "kahvi".
   05 FILLER PIC X(36) VALUE "%4Baffee".
   05 FILLER PIC X(36) VALUE "%CE%BA%CE%B1%CF%86%CE%AD".
   05 FILLER PIC X(36) VALUE "%E0%A4%95%E0%A5%8C%E0%A4%AB%E0%A5%80".
   05 FILLER PIC X(36) VALUE "%E3%82%B3%E3%83%BC%E3%83%92%E3%83%BC".
   05 FILLER PIC X(36) VALUE "%EC%BB%A4%ED%94%BC".
   05 FILLER PIC X(36) VALUE "%D0%BA%D0%BE%D1%84%D0%B5".
   05 FILLER PIC X(36) VALUE "%E0%B8%81%E0%B8%B2%E0%B9%81%E0%B8%9F".
01 SCHEME-TABLE REDEFINES SCHEME-LIST.
   05 SCHEME-NAME      PIC X(36) OCCURS 23 TIMES.
01 SCHEME-INFO.
   05 SCHEME-LEN       BINARY-LONG OCCURS 23 TIMES.
01 SCHEME-I            BINARY-LONG.
01 SCHEME-FOUND        BINARY-LONG.
01 SCHEME-SIZE         BINARY-LONG.

01 POT-KIND            PIC X.               *> T: the teapot, C: a coffee pot, N: no pot
01 TARGET-END          BINARY-LONG.
01 PATH-AT             BINARY-LONG.
01 PATH-LEN            BINARY-LONG.
01 CT-OK               PIC X.
01 CT-END              BINARY-LONG.

*> the additions asked for, in order, and those that go in the cup, in pouring order
01 ITEM-TABLE.
   05 IT OCCURS 4096 TIMES.
      10 IT-MENU       BINARY-LONG.
      10 IT-Q          PIC X(18).           *> the weight: 9 digits, then 9 decimals
01 IT-COUNT            BINARY-LONG.
01 CUP-TABLE.
   05 CUP OCCURS 4096 TIMES.
      10 CUP-MENU      BINARY-LONG.
      10 CUP-Q         PIC X(18).
01 CUP-COUNT           BINARY-LONG.
01 CUP-J               BINARY-LONG.
01 ITEM-I              BINARY-LONG.
01 AA-I                BINARY-LONG.
01 OFF-MENU            PIC X.               *> Y: a name that is not on the menu
01 BAD-WEIGHT          PIC X.               *> Y: a q that is not a number
01 LIST-END            BINARY-LONG.
01 ITEM-AT             BINARY-LONG.
01 ITEM-END            BINARY-LONG.
01 X-AT                BINARY-LONG.
01 X-END               BINARY-LONG.
01 NAME-END            BINARY-LONG.
01 ITEM-MENU           BINARY-LONG.
01 ITEM-Q              PIC X(18).
01 ITEM-Q-PARTS REDEFINES ITEM-Q.
   05 ITEM-Q-INT       PIC X(9).
   05 ITEM-Q-FRAC      PIC X(9).
01 WEIGHT-ONE          PIC X(18) VALUE "000000001000000000".
01 WEIGHT-NONE         PIC X(18) VALUE ALL "0".
01 W-NEGATIVE          PIC X.
01 DIGITS-AT           BINARY-LONG.
01 INT-LEN             BINARY-LONG.
01 FRAC-LEN            BINARY-LONG.
01 PARAM-AT            BINARY-LONG.
01 P-AT                BINARY-LONG.
01 P-END               BINARY-LONG.
01 EQ-AT               BINARY-LONG.
01 KEY-END             BINARY-LONG.

*> ── The answer ──────────────────────────────────────────────────────────────
*> the status lines, after "HTTP/1.1 ", by their number in STATUS-TABLE
78 S-OK                 VALUE 1.
78 S-BAD-REQUEST        VALUE 2.
78 S-NOT-FOUND          VALUE 3.
78 S-NOT-ALLOWED        VALUE 4.
78 S-NOT-ACCEPTABLE     VALUE 5.
78 S-TOO-LARGE          VALUE 6.
78 S-UNSUPPORTED-TYPE   VALUE 7.
78 S-TEAPOT             VALUE 8.
78 S-HEAD-TOO-LARGE     VALUE 9.
78 S-NOT-IMPLEMENTED    VALUE 10.
78 S-BAD-VERSION        VALUE 11.
01 STATUS-LIST.
   05 FILLER PIC X(36) VALUE "200 OK".
   05 FILLER PIC X(36) VALUE "400 Bad Request".
   05 FILLER PIC X(36) VALUE "404 Not Found".
   05 FILLER PIC X(36) VALUE "405 Method Not Allowed".
   05 FILLER PIC X(36) VALUE "406 Not Acceptable".
   05 FILLER PIC X(36) VALUE "413 Content Too Large".
   05 FILLER PIC X(36) VALUE "415 Unsupported Media Type".
   05 FILLER PIC X(36) VALUE "418 I'm a teapot".
   05 FILLER PIC X(36) VALUE "431 Request Header Fields Too Large".
   05 FILLER PIC X(36) VALUE "501 Not Implemented".
   05 FILLER PIC X(36) VALUE "505 HTTP Version Not Supported".
01 STATUS-TABLE REDEFINES STATUS-LIST.
   05 STATUS-TEXT      PIC X(36) OCCURS 11 TIMES.
01 STATUS-INFO.
   05 STATUS-SIZE      BINARY-LONG OCCURS 11 TIMES.
01 STATUS-I            BINARY-LONG.

01 A-STATUS            USAGE INDEX.         *> the answer's status line (S-...)
01 A-SAFE              PIC X.
   88 SAFE-NONE        VALUE " ".
   88 SAFE-NO          VALUE "N".
   88 SAFE-AWAKE       VALUE "A".
01 BODY-BUF            PIC X(32768).
01 BODY-LEN            BINARY-LONG.
01 LEN-DIGITS          PIC 9(9).
01 LEN-AT              BINARY-LONG.

*> what every answer of its kind carries
01 HTTP-VERSION        PIC X(9)  VALUE "HTTP/1.1 ".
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
    PERFORM VARYING SCHEME-I FROM 1 BY 1 UNTIL SCHEME-I > 23
        MOVE FUNCTION LENGTH(FUNCTION TRIM(SCHEME-NAME(SCHEME-I) TRAILING))
          TO SCHEME-LEN(SCHEME-I)
    END-PERFORM
    PERFORM VARYING STATUS-I FROM 1 BY 1 UNTIL STATUS-I > 11
        MOVE FUNCTION LENGTH(FUNCTION TRIM(STATUS-TEXT(STATUS-I) TRAILING))
          TO STATUS-SIZE(STATUS-I)
    END-PERFORM.

COUNT-WORKERS.
    *> a worker for every CPU this process may run on: the container's cpuset
    MOVE LOW-VALUES TO CPU-MASK
    CALL "sched_getaffinity" USING BY VALUE 0 BY VALUE 128 BY REFERENCE CPU-MASK
        RETURNING RC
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
    CALL "__errno_location" RETURNING ERRNO-PTR
    SET ADDRESS OF SYS-ERRNO TO ERRNO-PTR
    CALL "socket" USING BY VALUE AF-INET BY VALUE SOCK-STREAM-NB BY VALUE 0
        RETURNING LISTEN-FD
    IF LISTEN-FD < 0
        DISPLAY "pot: socket failed, errno " SYS-ERRNO UPON SYSERR
        MOVE 1 TO RETURN-CODE
        STOP RUN
    END-IF
    CALL "setsockopt" USING BY VALUE LISTEN-FD BY VALUE SOL-SOCKET BY VALUE SO-REUSEADDR
        BY REFERENCE INT-ONE BY VALUE 4 RETURNING RC
    CALL "setsockopt" USING BY VALUE LISTEN-FD BY VALUE SOL-SOCKET BY VALUE SO-REUSEPORT
        BY REFERENCE INT-ONE BY VALUE 4 RETURNING RC
    CALL "bind" USING BY VALUE LISTEN-FD BY REFERENCE LISTEN-ADDR BY VALUE 16
        RETURNING RC
    IF RC < 0
        DISPLAY "pot: bind to :8080 failed, errno " SYS-ERRNO UPON SYSERR
        MOVE 1 TO RETURN-CODE
        STOP RUN
    END-IF
    CALL "listen" USING BY VALUE LISTEN-FD BY VALUE 65535 RETURNING RC
    IF RC < 0
        DISPLAY "pot: listen failed, errno " SYS-ERRNO UPON SYSERR
        MOVE 1 TO RETURN-CODE
        STOP RUN
    END-IF
    CALL "epoll_create1" USING BY VALUE 0 RETURNING EPOLL-FD
    MOVE LISTEN-FD TO IN-EVENT-FD
    CALL "epoll_ctl" USING BY VALUE EPOLL-FD BY VALUE EPOLL-CTL-ADD BY VALUE LISTEN-FD
        BY REFERENCE IN-EVENT RETURNING RC.

EVENT-LOOP.
    PERFORM FOREVER
        CALL "epoll_wait" USING BY VALUE EPOLL-FD BY REFERENCE EVENT-LIST
            BY VALUE MAX-EVENTS BY VALUE -1 RETURNING EVENT-COUNT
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
    *> every connection waiting, into the epoll set, to be read when data comes
    PERFORM FOREVER
        CALL "accept4" USING BY VALUE LISTEN-FD BY VALUE NO-ADDR BY VALUE NO-ADDR
            BY VALUE SOCK-NONBLOCK RETURNING NEW-SOCK
        IF NEW-SOCK < 0
            EXIT PERFORM
        END-IF
        IF NEW-SOCK >= MAX-FDS
            CALL "close" USING BY VALUE NEW-SOCK RETURNING RC
            EXIT PERFORM CYCLE
        END-IF
        CALL "setsockopt" USING BY VALUE NEW-SOCK BY VALUE IPPROTO-TCP BY VALUE TCP-NODELAY
            BY REFERENCE INT-ONE BY VALUE 4 RETURNING RC
        MOVE NEW-SOCK TO IN-EVENT-FD
        CALL "epoll_ctl" USING BY VALUE EPOLL-FD BY VALUE EPOLL-CTL-ADD BY VALUE NEW-SOCK
            BY REFERENCE IN-EVENT RETURNING RC
    END-PERFORM.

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
    CALL "read" USING BY VALUE SOCK BY REFERENCE RBUF(RLEN + 1:) BY VALUE IO-LEN
        RETURNING IO-RESULT
    IF IO-RESULT <= 0
        IF IO-RESULT < 0 AND (SYS-ERRNO = E-AGAIN OR SYS-ERRNO = E-INTR)
            EXIT PARAGRAPH                      *> nothing after all: the kept bytes stay
        END-IF
        PERFORM CLOSE-CONNECTION                *> the peer closed, or the connection failed
        EXIT PARAGRAPH
    END-IF
    ADD IO-RESULT TO RLEN
    MOVE ZERO TO C-IN-LEN(CX)
    MOVE ONE TO RPOS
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
        CALL "send" USING BY VALUE SOCK BY REFERENCE WBUF(SENT + 1:) BY VALUE IO-LEN
            BY VALUE MSG-NOSIGNAL RETURNING IO-RESULT
        EVALUATE TRUE
            WHEN IO-RESULT > 0
                ADD IO-RESULT TO SENT
            WHEN IO-RESULT < 0 AND SYS-ERRNO = E-INTR
                CONTINUE
            WHEN IO-RESULT = 0 OR SYS-ERRNO = E-AGAIN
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
        BY REFERENCE OUT-EVENT RETURNING RC.

SEND-HELD.
    *> the connection is writable again: send what it kept, then read it again
    SET ADDRESS OF HOLD-AREA TO C-HOLD(CX)
    PERFORM UNTIL C-OUT-OFF(CX) >= C-OUT-LEN(CX)
        MOVE C-OUT-LEN(CX) TO IO-LEN
        SUBTRACT C-OUT-OFF(CX) FROM IO-LEN
        CALL "send" USING BY VALUE SOCK BY REFERENCE HOLD-OUT(C-OUT-OFF(CX) + 1:)
            BY VALUE IO-LEN BY VALUE MSG-NOSIGNAL RETURNING IO-RESULT
        EVALUATE TRUE
            WHEN IO-RESULT > 0
                ADD IO-RESULT TO C-OUT-OFF(CX)
            WHEN IO-RESULT < 0 AND SYS-ERRNO = E-INTR
                CONTINUE
            WHEN IO-RESULT = 0 OR SYS-ERRNO = E-AGAIN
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
        BY REFERENCE IN-EVENT RETURNING RC
    *> requests that were read but not answered yet
    IF C-IN-LEN(CX) > 0
        MOVE C-IN-LEN(CX) TO RLEN
        MOVE HOLD-IN(1:RLEN) TO RBUF(1:RLEN)
        MOVE ZERO TO C-IN-LEN(CX)
        MOVE ONE TO RPOS
        PERFORM ANSWER-REQUESTS
    END-IF.

ENSURE-HOLD.
    IF C-HOLD(CX) = NULL
        ALLOCATE HOLD-SIZE CHARACTERS RETURNING C-HOLD(CX)
    END-IF
    SET ADDRESS OF HOLD-AREA TO C-HOLD(CX).

CLOSE-CONNECTION.
    CALL "close" USING BY VALUE SOCK RETURNING RC
    IF C-HOLD(CX) NOT = NULL
        FREE C-HOLD(CX)
        SET C-HOLD(CX) TO NULL
    END-IF
    MOVE ZERO TO C-IN-LEN(CX) C-OUT-LEN(CX) C-OUT-OFF(CX)
    MOVE 'N' TO C-CLOSING(CX).

*> ── HTTP/1.1 ────────────────────────────────────────────────────────────────

PARSE-REQUEST.
    *> Is a whole request at RBUF(RPOS:)? R-STATE I: not yet. C: yes, R-LEN bytes of
    *> it, with R-STATUS 0 or the error to answer it with. A request that cannot be
    *> framed is answered at once, and its connection closed.
    MOVE 'I' TO R-STATE
    SET R-STATUS TO 0
    MOVE ZERO TO R-LEN R-AA-COUNT R-CT-LEN
    MOVE MINUS-ONE TO R-BODY-LEN
    MOVE 'N' TO R-CLOSE R-KEEP R-HTTP10 R-CODED
    *> empty lines before a request line are skipped
    PERFORM UNTIL RPOS > RLEN
        IF RBUF(RPOS:1) NOT = X"0D" AND RBUF(RPOS:1) NOT = X"0A"
            EXIT PERFORM
        END-IF
        ADD 1 TO RPOS
    END-PERFORM
    IF RPOS > RLEN
        EXIT PARAGRAPH
    END-IF
    *> the request line
    MOVE RPOS TO LINE-AT
    PERFORM FIND-LINE-END
    IF LINE-LF = 0
        PERFORM CHECK-HEAD-SIZE
        EXIT PARAGRAPH
    END-IF
    PERFORM PARSE-REQUEST-LINE
    IF R-STATUS NOT = 0
        PERFORM REFUSE-REQUEST
        EXIT PARAGRAPH
    END-IF
    *> the header lines, to the empty one
    PERFORM FOREVER
        MOVE LINE-LF TO LINE-AT
        ADD 1 TO LINE-AT
        PERFORM FIND-LINE-END
        IF LINE-LF = 0
            PERFORM CHECK-HEAD-SIZE
            EXIT PARAGRAPH
        END-IF
        IF LINE-END = LINE-AT
            EXIT PERFORM
        END-IF
        PERFORM PARSE-HEADER
        IF R-STATUS NOT = 0
            PERFORM REFUSE-REQUEST
            EXIT PARAGRAPH
        END-IF
    END-PERFORM
    IF R-CODED = 'Y'
        SET R-STATUS TO S-NOT-IMPLEMENTED       *> no chunked bodies here
        PERFORM REFUSE-REQUEST
        EXIT PARAGRAPH
    END-IF
    *> the body: Content-Length bytes
    IF R-BODY-LEN < 0
        MOVE ZERO TO R-BODY-LEN
    END-IF
    MOVE LINE-LF TO R-BODY-POS
    ADD 1 TO R-BODY-POS
    MOVE R-BODY-POS TO R-LAST
    ADD R-BODY-LEN TO R-LAST
    SUBTRACT 1 FROM R-LAST
    MOVE R-LAST TO R-LEN
    SUBTRACT RPOS FROM R-LEN
    ADD 1 TO R-LEN
    IF R-LAST > RLEN
        IF R-LEN > RBUF-CAP
            SET R-STATUS TO S-TOO-LARGE
            PERFORM REFUSE-REQUEST
        END-IF
        EXIT PARAGRAPH                          *> the rest of the body is still coming
    END-IF
    IF R-HTTP10 = 'Y' AND R-KEEP = 'N'
        MOVE 'Y' TO R-CLOSE
    END-IF
    MOVE 'C' TO R-STATE.

CHECK-HEAD-SIZE.
    *> the head has not all come: wait for more, unless it fills the buffer already
    IF RPOS = 1 AND RLEN >= RBUF-CAP
        SET R-STATUS TO S-HEAD-TOO-LARGE
        PERFORM REFUSE-REQUEST
    END-IF.

REFUSE-REQUEST.
    MOVE 'C' TO R-STATE
    MOVE ZERO TO R-LEN
    MOVE 'Y' TO R-CLOSE.

FIND-LINE-END.
    *> from LINE-AT: LINE-LF, the line's LF (0 when it has not come yet), and LINE-END,
    *> one past its content - a CR before the LF is not content
    MOVE ZERO TO LINE-LF
    PERFORM VARYING SCAN FROM LINE-AT BY 1 UNTIL SCAN > RLEN
        IF RBUF(SCAN:1) = X"0A"
            MOVE SCAN TO LINE-LF
            EXIT PERFORM
        END-IF
    END-PERFORM
    IF LINE-LF > 0
        MOVE LINE-LF TO LINE-END
        IF LINE-END > LINE-AT
            IF RBUF(LINE-END - 1:1) = X"0D"
                SUBTRACT 1 FROM LINE-END
            END-IF
        END-IF
    END-IF.

PARSE-REQUEST-LINE.
    *> method SP request-target SP HTTP-version
    MOVE LINE-AT TO R-METHOD-POS
    PERFORM VARYING SCAN FROM LINE-AT BY 1
            UNTIL SCAN >= LINE-END OR RBUF(SCAN:1) = SPACE
        CONTINUE
    END-PERFORM
    MOVE SCAN TO R-METHOD-LEN
    SUBTRACT LINE-AT FROM R-METHOD-LEN
    MOVE SCAN TO R-TARGET-POS
    ADD 1 TO R-TARGET-POS
    PERFORM VARYING SCAN FROM R-TARGET-POS BY 1
            UNTIL SCAN >= LINE-END OR RBUF(SCAN:1) = SPACE
        CONTINUE
    END-PERFORM
    MOVE SCAN TO R-TARGET-LEN
    SUBTRACT R-TARGET-POS FROM R-TARGET-LEN
    MOVE LINE-END TO FIELD-LEN                  *> the version's length
    SUBTRACT SCAN FROM FIELD-LEN
    SUBTRACT 1 FROM FIELD-LEN
    EVALUATE TRUE
        WHEN R-METHOD-LEN = 0 OR R-TARGET-LEN <= 0 OR FIELD-LEN NOT = 8
            SET R-STATUS TO S-BAD-REQUEST
        WHEN RBUF(SCAN + 1:8) = "HTTP/1.1"
            CONTINUE
        WHEN RBUF(SCAN + 1:8) = "HTTP/1.0"
            MOVE 'Y' TO R-HTTP10
        WHEN RBUF(SCAN + 1:5) = "HTTP/"
            SET R-STATUS TO S-BAD-VERSION
        WHEN OTHER
            SET R-STATUS TO S-BAD-REQUEST
    END-EVALUATE.

PARSE-HEADER.
    *> name ":" OWS value OWS. The names that matter are matched in any case, the way
    *> they are usually written first.
    PERFORM VARYING SCAN FROM LINE-AT BY 1
            UNTIL SCAN >= LINE-END OR RBUF(SCAN:1) = ":"
        CONTINUE
    END-PERFORM
    IF SCAN >= LINE-END OR SCAN = LINE-AT
        SET R-STATUS TO S-BAD-REQUEST
        EXIT PARAGRAPH
    END-IF
    MOVE SCAN TO NAME-LEN
    SUBTRACT LINE-AT FROM NAME-LEN
    MOVE SCAN TO VALUE-AT
    ADD 1 TO VALUE-AT
    MOVE LINE-END TO VALUE-END
    PERFORM UNTIL VALUE-AT >= VALUE-END
        IF RBUF(VALUE-AT:1) NOT = SPACE AND RBUF(VALUE-AT:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        ADD 1 TO VALUE-AT
    END-PERFORM
    PERFORM UNTIL VALUE-END <= VALUE-AT
        IF RBUF(VALUE-END - 1:1) NOT = SPACE AND RBUF(VALUE-END - 1:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM VALUE-END
    END-PERFORM
    EVALUATE NAME-LEN
        WHEN 12
            IF RBUF(LINE-AT:12) = "Content-Type"
               OR FUNCTION LOWER-CASE(RBUF(LINE-AT:12)) = "content-type"
                MOVE VALUE-AT TO R-CT-POS
                MOVE VALUE-END TO R-CT-LEN
                SUBTRACT VALUE-AT FROM R-CT-LEN
            END-IF
        WHEN 14
            IF RBUF(LINE-AT:14) = "Content-Length"
               OR FUNCTION LOWER-CASE(RBUF(LINE-AT:14)) = "content-length"
                PERFORM TAKE-CONTENT-LENGTH
            END-IF
        WHEN 16
            IF RBUF(LINE-AT:16) = "Accept-Additions"
               OR FUNCTION LOWER-CASE(RBUF(LINE-AT:16)) = "accept-additions"
                PERFORM TAKE-ADDITIONS
            END-IF
        WHEN 10
            IF RBUF(LINE-AT:10) = "Connection"
               OR FUNCTION LOWER-CASE(RBUF(LINE-AT:10)) = "connection"
                PERFORM TAKE-CONNECTION
            END-IF
        WHEN 17
            IF RBUF(LINE-AT:17) = "Transfer-Encoding"
               OR FUNCTION LOWER-CASE(RBUF(LINE-AT:17)) = "transfer-encoding"
                MOVE 'Y' TO R-CODED
            END-IF
    END-EVALUATE.

TAKE-CONTENT-LENGTH.
    *> 1 to 9 digits, and the same number when it comes twice
    MOVE VALUE-END TO FIELD-LEN
    SUBTRACT VALUE-AT FROM FIELD-LEN
    IF FIELD-LEN < 1 OR FIELD-LEN > 9
        SET R-STATUS TO S-BAD-REQUEST
        EXIT PARAGRAPH
    END-IF
    PERFORM VARYING SCAN FROM VALUE-AT BY 1 UNTIL SCAN >= VALUE-END
        IF RBUF(SCAN:1) < "0" OR RBUF(SCAN:1) > "9"
            SET R-STATUS TO S-BAD-REQUEST
            EXIT PARAGRAPH
        END-IF
    END-PERFORM
    MOVE ALL "0" TO NUM-TEXT
    MOVE RBUF(VALUE-AT:FIELD-LEN) TO NUM-TEXT(10 - FIELD-LEN:FIELD-LEN)
    MOVE ZERO TO NUM-VAL
    ADD NUM-DIGITS TO NUM-VAL
    IF R-BODY-LEN >= 0 AND R-BODY-LEN NOT = NUM-VAL
        SET R-STATUS TO S-BAD-REQUEST
        EXIT PARAGRAPH
    END-IF
    MOVE NUM-VAL TO R-BODY-LEN.

TAKE-ADDITIONS.
    *> the value is read once the pot is known: the teapot never reads it
    IF R-AA-COUNT >= MAX-AA
        SET R-STATUS TO S-HEAD-TOO-LARGE
        EXIT PARAGRAPH
    END-IF
    ADD 1 TO R-AA-COUNT
    MOVE VALUE-AT TO R-AA-POS(R-AA-COUNT)
    MOVE VALUE-END TO R-AA-LEN(R-AA-COUNT)
    SUBTRACT VALUE-AT FROM R-AA-LEN(R-AA-COUNT).

TAKE-CONNECTION.
    MOVE VALUE-END TO FIELD-LEN
    SUBTRACT VALUE-AT FROM FIELD-LEN
    IF FIELD-LEN > 64
        MOVE 64 TO FIELD-LEN
    END-IF
    MOVE SPACES TO HEADER-VALUE
    IF FIELD-LEN > 0
        MOVE FUNCTION LOWER-CASE(RBUF(VALUE-AT:FIELD-LEN)) TO HEADER-VALUE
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

*> ── HTCPCP ──────────────────────────────────────────────────────────────────

ANSWER-REQUEST.
    IF R-STATUS NOT = 0
        PERFORM ANSWER-ERROR
        EXIT PARAGRAPH
    END-IF
    PERFORM FIND-POT
    EVALUATE TRUE
        WHEN POT-KIND = 'N'
            SET R-STATUS TO S-NOT-FOUND
            PERFORM ANSWER-ERROR
        WHEN POT-KIND = 'T'
            PERFORM ANSWER-TEAPOT               *> whatever else it asks for
        WHEN R-METHOD-LEN NOT = 4
          OR (RBUF(R-METHOD-POS:4) NOT = "BREW" AND RBUF(R-METHOD-POS:4) NOT = "POST")
            SET R-STATUS TO S-NOT-ALLOWED
            PERFORM ANSWER-ERROR
        WHEN OTHER
            PERFORM CHECK-CONTENT-TYPE
            IF CT-OK = 'Y'
                PERFORM ANSWER-COFFEE
            ELSE
                SET R-STATUS TO S-UNSUPPORTED-TYPE
                PERFORM ANSWER-ERROR
            END-IF
    END-EVALUATE.

FIND-POT.
    *> the pot a target names: /pot-N, or <coffee-scheme>://<host>/pot-N
    MOVE 'N' TO POT-KIND
    IF RBUF(R-TARGET-POS:1) = "/"
        MOVE R-TARGET-POS TO PATH-AT
        MOVE R-TARGET-LEN TO PATH-LEN
    ELSE
        *> the scheme runs to the first ":", which "//" follows
        MOVE R-TARGET-POS TO TARGET-END
        ADD R-TARGET-LEN TO TARGET-END
        PERFORM VARYING SCAN FROM R-TARGET-POS BY 1
                UNTIL SCAN >= TARGET-END OR RBUF(SCAN:1) = ":"
            CONTINUE
        END-PERFORM
        MOVE SCAN TO FIELD-LEN                  *> where the "//" ends
        ADD 2 TO FIELD-LEN
        IF FIELD-LEN >= TARGET-END
            EXIT PARAGRAPH
        END-IF
        IF RBUF(SCAN + 1:2) NOT = "//"
            EXIT PARAGRAPH
        END-IF
        MOVE SCAN TO SCHEME-SIZE
        SUBTRACT R-TARGET-POS FROM SCHEME-SIZE
        MOVE ZERO TO SCHEME-FOUND
        PERFORM VARYING SCHEME-I FROM ONE BY 1 UNTIL SCHEME-I > 23
            IF SCHEME-LEN(SCHEME-I) = SCHEME-SIZE
                IF RBUF(R-TARGET-POS:SCHEME-SIZE) = SCHEME-NAME(SCHEME-I)(1:SCHEME-SIZE)
                    MOVE SCHEME-I TO SCHEME-FOUND
                    EXIT PERFORM
                END-IF
            END-IF
        END-PERFORM
        IF SCHEME-FOUND = 0
            EXIT PARAGRAPH
        END-IF
        *> the path starts at the first "/" after the host
        ADD 3 TO SCAN
        PERFORM UNTIL SCAN >= TARGET-END
            IF RBUF(SCAN:1) = "/"
                EXIT PERFORM
            END-IF
            ADD 1 TO SCAN
        END-PERFORM
        IF SCAN >= TARGET-END
            EXIT PARAGRAPH
        END-IF
        MOVE SCAN TO PATH-AT
        MOVE TARGET-END TO PATH-LEN
        SUBTRACT SCAN FROM PATH-LEN
    END-IF
    *> /pot- and digits: the teapot when every digit is 0
    IF PATH-LEN < 6
        EXIT PARAGRAPH
    END-IF
    IF RBUF(PATH-AT:5) NOT = "/pot-"
        EXIT PARAGRAPH
    END-IF
    MOVE 'T' TO POT-KIND
    MOVE PATH-AT TO TARGET-END
    ADD PATH-LEN TO TARGET-END
    MOVE PATH-AT TO SCAN
    ADD 5 TO SCAN
    PERFORM UNTIL SCAN >= TARGET-END
        IF RBUF(SCAN:1) < "0" OR RBUF(SCAN:1) > "9"
            MOVE 'N' TO POT-KIND
            EXIT PARAGRAPH
        END-IF
        IF RBUF(SCAN:1) NOT = "0"
            MOVE 'C' TO POT-KIND
        END-IF
        ADD 1 TO SCAN
    END-PERFORM.

CHECK-CONTENT-TYPE.
    *> message/coffeepot or application/coffee-pot-command, in any case, parameters aside
    MOVE 'N' TO CT-OK
    IF R-CT-LEN = 0
        EXIT PARAGRAPH
    END-IF
    MOVE R-CT-POS TO CT-END
    ADD R-CT-LEN TO CT-END
    PERFORM VARYING SCAN FROM R-CT-POS BY 1 UNTIL SCAN >= CT-END OR RBUF(SCAN:1) = ";"
        CONTINUE
    END-PERFORM
    PERFORM UNTIL SCAN <= R-CT-POS
        IF RBUF(SCAN - 1:1) NOT = SPACE AND RBUF(SCAN - 1:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM SCAN
    END-PERFORM
    MOVE SCAN TO FIELD-LEN
    SUBTRACT R-CT-POS FROM FIELD-LEN
    EVALUATE FIELD-LEN
        WHEN 17
            IF RBUF(R-CT-POS:17) = "message/coffeepot"
               OR FUNCTION LOWER-CASE(RBUF(R-CT-POS:17)) = "message/coffeepot"
                MOVE 'Y' TO CT-OK
            END-IF
        WHEN 30
            IF RBUF(R-CT-POS:30) = "application/coffee-pot-command"
               OR FUNCTION LOWER-CASE(RBUF(R-CT-POS:30)) = "application/coffee-pot-command"
                MOVE 'Y' TO CT-OK
            END-IF
    END-EVALUATE.

ANSWER-COFFEE.
    PERFORM READ-ADDITIONS
    EVALUATE TRUE
        WHEN OFF-MENU = 'Y'
            PERFORM ANSWER-MENU
        WHEN BAD-WEIGHT = 'Y'
            SET R-STATUS TO S-BAD-REQUEST
            PERFORM ANSWER-ERROR
        WHEN R-BODY-LEN = 5 AND RBUF(R-BODY-POS:5) = "start"
            PERFORM POUR-CUP
            PERFORM ANSWER-OK
        WHEN R-BODY-LEN = 4 AND RBUF(R-BODY-POS:4) = "stop"
            MOVE BODY-STOPPED TO BODY-BUF(1:LENGTH OF BODY-STOPPED)
            MOVE ZERO TO BODY-LEN
            ADD LENGTH OF BODY-STOPPED TO BODY-LEN
            PERFORM ANSWER-OK
        WHEN OTHER
            SET R-STATUS TO S-BAD-REQUEST       *> the body is start or stop
            PERFORM ANSWER-ERROR
    END-EVALUATE.

READ-ADDITIONS.
    *> every item of every Accept-Additions value, in the order asked for: a name, then
    *> ;-separated parameters, of which q is the weight
    MOVE ZERO TO IT-COUNT
    MOVE 'N' TO OFF-MENU BAD-WEIGHT
    PERFORM VARYING AA-I FROM ONE BY 1 UNTIL AA-I > R-AA-COUNT
        MOVE R-AA-POS(AA-I) TO ITEM-AT
        MOVE ITEM-AT TO LIST-END
        ADD R-AA-LEN(AA-I) TO LIST-END
        PERFORM UNTIL ITEM-AT > LIST-END
            PERFORM VARYING SCAN FROM ITEM-AT BY 1
                    UNTIL SCAN >= LIST-END OR RBUF(SCAN:1) = ","
                CONTINUE
            END-PERFORM
            MOVE SCAN TO ITEM-END
            PERFORM READ-ITEM
            MOVE ITEM-END TO ITEM-AT
            ADD 1 TO ITEM-AT
        END-PERFORM
    END-PERFORM.

READ-ITEM.
    *> RBUF(ITEM-AT:ITEM-END - ITEM-AT), less the spaces around it; empty, it is no item
    MOVE ITEM-AT TO X-AT
    MOVE ITEM-END TO X-END
    PERFORM UNTIL X-AT >= X-END
        IF RBUF(X-AT:1) NOT = SPACE AND RBUF(X-AT:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        ADD 1 TO X-AT
    END-PERFORM
    PERFORM UNTIL X-END <= X-AT
        IF RBUF(X-END - 1:1) NOT = SPACE AND RBUF(X-END - 1:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM X-END
    END-PERFORM
    IF X-AT >= X-END
        EXIT PARAGRAPH
    END-IF
    *> the name runs to the first ";"
    PERFORM VARYING SCAN FROM X-AT BY 1 UNTIL SCAN >= X-END OR RBUF(SCAN:1) = ";"
        CONTINUE
    END-PERFORM
    MOVE SCAN TO PARAM-AT
    MOVE SCAN TO NAME-END
    PERFORM UNTIL NAME-END <= X-AT
        IF RBUF(NAME-END - 1:1) NOT = SPACE AND RBUF(NAME-END - 1:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM NAME-END
    END-PERFORM
    MOVE NAME-END TO NAME-LEN
    SUBTRACT X-AT FROM NAME-LEN
    MOVE ZERO TO ITEM-MENU
    PERFORM VARYING MENU-I FROM ONE BY 1 UNTIL MENU-I > 14
        IF MENU-LEN(MENU-I) = NAME-LEN
            IF RBUF(X-AT:NAME-LEN) = MENU-NAME(MENU-I)(1:NAME-LEN)
                MOVE MENU-I TO ITEM-MENU
                EXIT PERFORM
            END-IF
        END-IF
    END-PERFORM
    IF ITEM-MENU = 0
        MOVE 'Y' TO OFF-MENU
    END-IF
    *> its parameters, each to the next ";"
    MOVE WEIGHT-ONE TO ITEM-Q
    PERFORM UNTIL PARAM-AT >= X-END
        MOVE PARAM-AT TO P-AT
        ADD 1 TO P-AT
        PERFORM VARYING SCAN FROM P-AT BY 1 UNTIL SCAN >= X-END OR RBUF(SCAN:1) = ";"
            CONTINUE
        END-PERFORM
        MOVE SCAN TO PARAM-AT
        MOVE SCAN TO P-END
        PERFORM READ-PARAMETER
    END-PERFORM
    IF ITEM-MENU > 0 AND IT-COUNT < MAX-ITEMS
        ADD 1 TO IT-COUNT
        MOVE ITEM-MENU TO IT-MENU(IT-COUNT)
        MOVE ITEM-Q TO IT-Q(IT-COUNT)
    END-IF.

READ-PARAMETER.
    *> RBUF(P-AT:P-END - P-AT): key "=" value, spaces allowed around both; q, in any
    *> case, is the weight, and any other key does not matter
    PERFORM UNTIL P-AT >= P-END
        IF RBUF(P-AT:1) NOT = SPACE AND RBUF(P-AT:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        ADD 1 TO P-AT
    END-PERFORM
    PERFORM UNTIL P-END <= P-AT
        IF RBUF(P-END - 1:1) NOT = SPACE AND RBUF(P-END - 1:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM P-END
    END-PERFORM
    PERFORM VARYING EQ-AT FROM P-AT BY 1 UNTIL EQ-AT >= P-END OR RBUF(EQ-AT:1) = "="
        CONTINUE
    END-PERFORM
    MOVE EQ-AT TO KEY-END
    PERFORM UNTIL KEY-END <= P-AT
        IF RBUF(KEY-END - 1:1) NOT = SPACE AND RBUF(KEY-END - 1:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM KEY-END
    END-PERFORM
    MOVE KEY-END TO FIELD-LEN
    SUBTRACT P-AT FROM FIELD-LEN
    IF FIELD-LEN NOT = 1
        EXIT PARAGRAPH
    END-IF
    IF RBUF(P-AT:1) NOT = "q" AND RBUF(P-AT:1) NOT = "Q"
        EXIT PARAGRAPH
    END-IF
    IF EQ-AT >= P-END
        MOVE 'Y' TO BAD-WEIGHT                  *> a q with no value
        EXIT PARAGRAPH
    END-IF
    MOVE EQ-AT TO P-AT
    ADD 1 TO P-AT
    PERFORM UNTIL P-AT >= P-END
        IF RBUF(P-AT:1) NOT = SPACE AND RBUF(P-AT:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        ADD 1 TO P-AT
    END-PERFORM
    PERFORM READ-WEIGHT.

READ-WEIGHT.
    *> RBUF(P-AT:P-END - P-AT) is [+|-] digits [. digits], with a digit somewhere: as
    *> ITEM-Q, 9 digits and then 9 decimals. A weight below 0 is 0; either way the
    *> addition stays out of the cup.
    MOVE WEIGHT-NONE TO ITEM-Q
    MOVE 'N' TO W-NEGATIVE
    MOVE P-AT TO SCAN
    IF SCAN < P-END
        IF RBUF(SCAN:1) = "+" OR RBUF(SCAN:1) = "-"
            IF RBUF(SCAN:1) = "-"
                MOVE 'Y' TO W-NEGATIVE
            END-IF
            ADD 1 TO SCAN
        END-IF
    END-IF
    *> the digits before the point
    MOVE SCAN TO DIGITS-AT
    PERFORM UNTIL SCAN >= P-END
        IF RBUF(SCAN:1) < "0" OR RBUF(SCAN:1) > "9"
            EXIT PERFORM
        END-IF
        ADD 1 TO SCAN
    END-PERFORM
    MOVE SCAN TO INT-LEN
    SUBTRACT DIGITS-AT FROM INT-LEN
    IF INT-LEN > 9
        MOVE 'Y' TO BAD-WEIGHT
        EXIT PARAGRAPH
    END-IF
    IF INT-LEN > 0
        MOVE RBUF(DIGITS-AT:INT-LEN) TO ITEM-Q-INT(10 - INT-LEN:INT-LEN)
    END-IF
    *> the decimals, the first 9 of them
    MOVE ZERO TO FRAC-LEN
    IF SCAN < P-END
        IF RBUF(SCAN:1) = "."
            ADD 1 TO SCAN
            MOVE SCAN TO DIGITS-AT
            PERFORM UNTIL SCAN >= P-END
                IF RBUF(SCAN:1) < "0" OR RBUF(SCAN:1) > "9"
                    EXIT PERFORM
                END-IF
                ADD 1 TO SCAN
            END-PERFORM
            MOVE SCAN TO FRAC-LEN
            SUBTRACT DIGITS-AT FROM FRAC-LEN
            IF FRAC-LEN > 9
                MOVE ZERO TO FRAC-LEN
                ADD 9 TO FRAC-LEN
            END-IF
            IF FRAC-LEN > 0
                MOVE RBUF(DIGITS-AT:FRAC-LEN) TO ITEM-Q-FRAC(1:FRAC-LEN)
            END-IF
        END-IF
    END-IF
    IF SCAN < P-END OR (INT-LEN = 0 AND FRAC-LEN = 0)
        MOVE 'Y' TO BAD-WEIGHT
        EXIT PARAGRAPH
    END-IF
    IF W-NEGATIVE = 'Y'
        MOVE WEIGHT-NONE TO ITEM-Q
    END-IF.

POUR-CUP.
    *> the additions with a weight above 0, the heaviest first and equal weights in the
    *> order they were asked for - an insertion sort keeps that order - joined by ", "
    MOVE ZERO TO CUP-COUNT
    PERFORM VARYING ITEM-I FROM ONE BY 1 UNTIL ITEM-I > IT-COUNT
        IF IT-Q(ITEM-I) > WEIGHT-NONE
            MOVE CUP-COUNT TO CUP-J
            PERFORM UNTIL CUP-J < 1
                IF CUP-Q(CUP-J) >= IT-Q(ITEM-I)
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
        MOVE BODY-BLACK TO BODY-BUF(1:LENGTH OF BODY-BLACK)
        MOVE ZERO TO BODY-LEN
        ADD LENGTH OF BODY-BLACK TO BODY-LEN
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
    SET A-STATUS TO S-OK
    SET SAFE-AWAKE TO TRUE
    PERFORM VARYING ITEM-I FROM ONE BY 1 UNTIL ITEM-I > IT-COUNT
        IF IT-Q(ITEM-I) > WEIGHT-NONE
            IF MENU-ALCOHOL-LIST(IT-MENU(ITEM-I):1) = "Y"
                SET SAFE-NO TO TRUE
                EXIT PERFORM
            END-IF
        END-IF
    END-PERFORM
    PERFORM WRITE-ANSWER.

ANSWER-TEAPOT.
    SET A-STATUS TO S-TEAPOT
    SET SAFE-NONE TO TRUE
    MOVE BODY-TEAPOT TO BODY-BUF(1:LENGTH OF BODY-TEAPOT)
    MOVE ZERO TO BODY-LEN
    ADD LENGTH OF BODY-TEAPOT TO BODY-LEN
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
    SET A-STATUS TO S-NOT-ACCEPTABLE
    SET SAFE-NONE TO TRUE
    PERFORM WRITE-ANSWER.

ANSWER-ERROR.
    *> R-STATUS, with its reason phrase as the body
    SET A-STATUS TO R-STATUS
    SET SAFE-NONE TO TRUE
    MOVE STATUS-SIZE(A-STATUS) TO BODY-LEN
    SUBTRACT 4 FROM BODY-LEN
    MOVE STATUS-TEXT(A-STATUS)(5:BODY-LEN) TO BODY-BUF(1:BODY-LEN)
    PERFORM WRITE-ANSWER.

WRITE-ANSWER.
    *> the status line, the headers and the body, behind the answers already in WBUF
    MOVE WLEN TO W-PTR
    ADD 1 TO W-PTR
    MOVE HTTP-VERSION TO WBUF(W-PTR:LENGTH OF HTTP-VERSION)
    ADD LENGTH OF HTTP-VERSION TO W-PTR
    MOVE STATUS-TEXT(A-STATUS)(1:STATUS-SIZE(A-STATUS))
      TO WBUF(W-PTR:STATUS-SIZE(A-STATUS))
    ADD STATUS-SIZE(A-STATUS) TO W-PTR
    MOVE CRLF TO WBUF(W-PTR:LENGTH OF CRLF)
    ADD LENGTH OF CRLF TO W-PTR
    MOVE TYPE-LINE TO WBUF(W-PTR:LENGTH OF TYPE-LINE)
    ADD LENGTH OF TYPE-LINE TO W-PTR
    EVALUATE TRUE
        WHEN SAFE-NO
            MOVE SAFE-NO-LINE TO WBUF(W-PTR:LENGTH OF SAFE-NO-LINE)
            ADD LENGTH OF SAFE-NO-LINE TO W-PTR
        WHEN SAFE-AWAKE
            MOVE SAFE-AWAKE-LINE TO WBUF(W-PTR:LENGTH OF SAFE-AWAKE-LINE)
            ADD LENGTH OF SAFE-AWAKE-LINE TO W-PTR
    END-EVALUATE
    IF A-STATUS = S-NOT-ALLOWED
        MOVE ALLOW-LINE TO WBUF(W-PTR:LENGTH OF ALLOW-LINE)
        ADD LENGTH OF ALLOW-LINE TO W-PTR
    END-IF
    IF R-CLOSE = 'Y'
        MOVE CLOSE-LINE TO WBUF(W-PTR:LENGTH OF CLOSE-LINE)
        ADD LENGTH OF CLOSE-LINE TO W-PTR
    ELSE
        IF R-HTTP10 = 'Y'
            MOVE KEEP-ALIVE-LINE TO WBUF(W-PTR:LENGTH OF KEEP-ALIVE-LINE)
            ADD LENGTH OF KEEP-ALIVE-LINE TO W-PTR
        END-IF
    END-IF
    *> Content-Length, without the leading zeros
    MOVE LENGTH-NAME TO WBUF(W-PTR:LENGTH OF LENGTH-NAME)
    ADD LENGTH OF LENGTH-NAME TO W-PTR
    MOVE BODY-LEN TO LEN-DIGITS
    PERFORM VARYING LEN-AT FROM ONE BY 1
            UNTIL LEN-AT = 9 OR LEN-DIGITS(LEN-AT:1) NOT = "0"
        CONTINUE
    END-PERFORM
    MOVE ZERO TO FIELD-LEN
    ADD 10 TO FIELD-LEN
    SUBTRACT LEN-AT FROM FIELD-LEN
    MOVE LEN-DIGITS(LEN-AT:FIELD-LEN) TO WBUF(W-PTR:FIELD-LEN)
    ADD FIELD-LEN TO W-PTR
    MOVE HEAD-END TO WBUF(W-PTR:LENGTH OF HEAD-END)
    ADD LENGTH OF HEAD-END TO W-PTR
    MOVE BODY-BUF(1:BODY-LEN) TO WBUF(W-PTR:BODY-LEN)
    ADD BODY-LEN TO W-PTR
    MOVE W-PTR TO WLEN
    SUBTRACT 1 FROM WLEN.
