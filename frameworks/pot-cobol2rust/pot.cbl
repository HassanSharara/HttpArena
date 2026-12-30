      *> cobc: -fstatic-call
      *================================================================
      * POT - an HTCPCP (RFC 2324) coffee pot for the HTTP Arena
      * December Hackathon. One portable COBOL source that every
      * cobolverse compiler builds: plain fixed-format COBOL, no
      * ALLOCATE, no ADDRESS OF, no intrinsic functions.
      *
      * The system calls are CALLs of C library functions (static
      * calls): socket, setsockopt, bind, listen, epoll_create1,
      * epoll_ctl, epoll_wait, accept4, recv, send, close, fork and
      * sched_getaffinity. One process per CPU in the affinity mask,
      * each with its own SO_REUSEPORT listener and epoll loop.
      *================================================================
       IDENTIFICATION DIVISION.
       PROGRAM-ID. POT.
       DATA DIVISION.
       WORKING-STORAGE SECTION.
      *---------------------------------------------------------------
      * C constants, passed BY VALUE
      *---------------------------------------------------------------
       01 K-ZERO              BINARY-LONG VALUE 0.
       01 K-AF-INET           BINARY-LONG VALUE 2.
      * SOCK_STREAM (1) + SOCK_NONBLOCK (2048)
       01 K-SOCK-STREAM-NB    BINARY-LONG VALUE 2049.
       01 K-SOL-SOCKET        BINARY-LONG VALUE 1.
       01 K-SO-REUSEADDR      BINARY-LONG VALUE 2.
       01 K-SO-REUSEPORT      BINARY-LONG VALUE 15.
       01 K-IPPROTO-TCP       BINARY-LONG VALUE 6.
       01 K-TCP-NODELAY       BINARY-LONG VALUE 1.
       01 K-OPTLEN            BINARY-LONG VALUE 4.
       01 K-ADDRLEN           BINARY-LONG VALUE 16.
       01 K-BACKLOG           BINARY-LONG VALUE 65535.
       01 K-EPOLL-ADD         BINARY-LONG VALUE 1.
       01 K-MAXEV             BINARY-LONG VALUE 512.
       01 K-FOREVER           BINARY-LONG VALUE -1.
       01 K-NONBLOCK          BINARY-LONG VALUE 2048.
       01 K-NOSIGNAL          BINARY-LONG VALUE 16384.
       01 K-MASK-SIZE         BINARY-LONG VALUE 128.
       01 K-MAXFD             BINARY-LONG VALUE 8192.
       01 K-WB-SIZE           BINARY-LONG VALUE 16383.
       01 K-HOLD-SIZE         BINARY-LONG VALUE 1024.
       01 K-OB-FLUSH          BINARY-LONG VALUE 60000.
       01 INT-ONE             BINARY-LONG VALUE 1.
      * struct sockaddr_in for 0.0.0.0:8080 (family 2, port 0x1F90)
       01 LISTEN-ADDR         PIC X(16)
                              VALUE X"02001F90000000000000000000000000".
      * struct epoll_event, packed on x86-64: events, then 64-bit data
       01 EV-IN.
          05 EVI-MASK         BINARY-LONG UNSIGNED VALUE 1.
          05 EVI-FD            BINARY-LONG VALUE 0.
          05 EVI-PAD          BINARY-LONG VALUE 0.
       01 EVENTS.
          05 EV OCCURS 512.
             10 EV-MASK       BINARY-LONG UNSIGNED.
             10 EV-FD          BINARY-LONG.
             10 EV-PAD        BINARY-LONG.
       01 CPU-MASK.
          05 CPU-BYTE         BINARY-CHAR UNSIGNED OCCURS 128.
      *---------------------------------------------------------------
      * process and loop state
      *---------------------------------------------------------------
       01 RC                  BINARY-LONG.
       01 LFD                 BINARY-LONG.
       01 EPFD                BINARY-LONG.
       01 SFD                  BINARY-LONG.
       01 NFD                 BINARY-LONG.
       01 CX                  BINARY-LONG.
       01 NEV                 BINARY-LONG.
       01 EI                  BINARY-LONG.
       01 AK                  BINARY-LONG.
       01 NCPU                BINARY-LONG.
       01 WI                  BINARY-LONG.
       01 MI                  BINARY-LONG.
       01 MV                  BINARY-LONG.
       01 MR                  BINARY-LONG.
       01 CHILD-FLAG          PIC X VALUE "N".
          88 IS-CHILD         VALUE "Y".
       01 RUN-FLAG            PIC X VALUE "Y".
          88 RUNNING          VALUE "Y".
      *---------------------------------------------------------------
      * connections: what is left of a request that is still coming
      *---------------------------------------------------------------
       01 CONNS.
          05 CONN OCCURS 8192.
             10 C-LEN         BINARY-LONG.
             10 C-BUF         PIC X(1024).
      *---------------------------------------------------------------
      * buffers: what came in, what goes out, one answer's body
      *---------------------------------------------------------------
       01 WB                  PIC X(16384).
       01 WLEN                BINARY-LONG.
       01 WPOS                BINARY-LONG.
       01 AVAIL               BINARY-LONG.
       01 NREAD               BINARY-LONG.
       01 OB                  PIC X(65536).
       01 OLEN                BINARY-LONG.
       01 OPOS                BINARY-LONG.
       01 SPOS                BINARY-LONG.
       01 SLEFT               BINARY-LONG.
       01 NSENT               BINARY-LONG.
       01 BODY                PIC X(1024).
       01 BLEN                BINARY-LONG.
       01 BPOS                BINARY-LONG.
      *---------------------------------------------------------------
      * the parse of one request
      *---------------------------------------------------------------
       01 RS                  BINARY-LONG.
       01 REM                 BINARY-LONG.
       01 Q                   BINARY-LONG.
       01 H                   BINARY-LONG.
       01 E                   BINARY-LONG.
       01 LE                  BINARY-LONG.
       01 LL                  BINARY-LONG.
       01 T1                  BINARY-LONG.
       01 T2                  BINARY-LONG.
       01 TL                  BINARY-LONG.
       01 PP                  BINARY-LONG.
       01 BS                  BINARY-LONG.
       01 CL                  BINARY-LONG.
       01 AA-S                BINARY-LONG.
       01 AA-E                BINARY-LONG.
       01 P                   BINARY-LONG.
       01 NS                  BINARY-LONG.
       01 NL                  BINARY-LONG.
       01 QV                  BINARY-LONG.
       01 QD                  BINARY-LONG.
       01 QW                  BINARY-LONG.
       01 SI                  BINARY-LONG.
       01 SL                  BINARY-LONG.
       01 DGT                 BINARY-LONG.
       01 NDIG                BINARY-LONG.
      * I incomplete, H headers, D done, X bad request
       01 PSTATE              PIC X.
       01 MORE-FLAG           PIC X.
       01 CLOSE-FLAG          PIC X.
       01 STOP-FLAG           PIC X.
       01 TEAPOT-FLAG         PIC X.
       01 TARGET-OK           PIC X.
       01 OFFMENU-FLAG        PIC X.
       01 ALC-FLAG            PIC X.
       01 FOUND-FLAG          PIC X.
       01 HN                  PIC X(17).
       01 BYTE-GRP.
          05 BYTE-X           PIC X.
       01 BYTE-N REDEFINES BYTE-GRP BINARY-CHAR UNSIGNED.
      *---------------------------------------------------------------
      * the additions a request asks for
      *---------------------------------------------------------------
       01 NI                  BINARY-LONG.
       01 II                  BINARY-LONG.
       01 JJ                  BINARY-LONG.
       01 KM                  BINARY-LONG.
       01 KQ                  BINARY-LONG.
       01 ITEMS.
          05 ITEM OCCURS 64.
             10 IT-M          BINARY-LONG.
             10 IT-Q          BINARY-LONG.
      *---------------------------------------------------------------
      * RFC 2324: the menu (2.2.2.1) and the coffee schemes (3)
      *---------------------------------------------------------------
       01 MENU-DATA.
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
       01 MENU-TAB REDEFINES MENU-DATA.
          05 MENU-NAME        PIC X(13) OCCURS 14.
       01 MENU-LENS.
          05 MENU-LEN         BINARY-LONG OCCURS 14.
      * the first menu entry that is alcohol
       01 K-ALC-FIRST         BINARY-LONG VALUE 11.
       01 SCH-DATA.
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
          05 FILLER PIC X(36) VALUE
             "%CE%BA%CE%B1%CF%86%CE%AD".
          05 FILLER PIC X(36) VALUE
             "%E0%A4%95%E0%A5%8C%E0%A4%AB%E0%A5%80".
          05 FILLER PIC X(36) VALUE
             "%E3%82%B3%E3%83%BC%E3%83%92%E3%83%BC".
          05 FILLER PIC X(36) VALUE
             "%EC%BB%A4%ED%94%BC".
          05 FILLER PIC X(36) VALUE
             "%D0%BA%D0%BE%D1%84%D0%B5".
          05 FILLER PIC X(36) VALUE
             "%E0%B8%81%E0%B8%B2%E0%B9%81%E0%B8%9F".
       01 SCH-TAB REDEFINES SCH-DATA.
          05 SCH-NAME         PIC X(36) OCCURS 23.
       01 SCH-LENS.
          05 SCH-LEN          BINARY-LONG OCCURS 23.
       01 K-NSCH              BINARY-LONG VALUE 23.
      *---------------------------------------------------------------
      * the heads of the answers
      *---------------------------------------------------------------
       01 CRLF                PIC X(2) VALUE X"0D0A".
       01 CR-CHAR             PIC X VALUE X"0D".
       01 LF-CHAR             PIC X VALUE X"0A".
       01 TAB-CHAR            PIC X VALUE X"09".
       01 DIGITS              PIC X(10) VALUE "0123456789".
      * "HTTP/1.1 200 OK" CRLF "Content-Type: text/plain" CRLF "Safe: "
       01 HEAD-200.
          05 FILLER PIC X(15) VALUE "HTTP/1.1 200 OK".
          05 FILLER PIC X(2)  VALUE X"0D0A".
          05 FILLER PIC X(24) VALUE "Content-Type: text/plain".
          05 FILLER PIC X(2)  VALUE X"0D0A".
          05 FILLER PIC X(6)  VALUE "Safe: ".
       01 K-HEAD-200-LEN      BINARY-LONG VALUE 49.
       01 SAFE-NO             PIC X(2) VALUE "no".
       01 SAFE-AWAKE          PIC X(13) VALUE "if-user-awake".
      * CRLF "Content-Length: "
       01 HEAD-CL.
          05 FILLER PIC X(2)  VALUE X"0D0A".
          05 FILLER PIC X(16) VALUE "Content-Length: ".
       01 K-HEAD-CL-LEN       BINARY-LONG VALUE 18.
       01 HEAD-END            PIC X(4) VALUE X"0D0A0D0A".
       01 HEAD-406.
          05 FILLER PIC X(27) VALUE "HTTP/1.1 406 Not Acceptable".
          05 FILLER PIC X(2)  VALUE X"0D0A".
          05 FILLER PIC X(24) VALUE "Content-Type: text/plain".
       01 K-HEAD-406-LEN      BINARY-LONG VALUE 53.
       01 HEAD-418.
          05 FILLER PIC X(25) VALUE "HTTP/1.1 418 I'm a teapot".
          05 FILLER PIC X(2)  VALUE X"0D0A".
          05 FILLER PIC X(24) VALUE "Content-Type: text/plain".
       01 K-HEAD-418-LEN      BINARY-LONG VALUE 51.
       01 TEAPOT-BODY         PIC X(15) VALUE "short and stout".
       01 HEAD-400.
          05 FILLER PIC X(24) VALUE "HTTP/1.1 400 Bad Request".
          05 FILLER PIC X(2)  VALUE X"0D0A".
          05 FILLER PIC X(24) VALUE "Content-Type: text/plain".
          05 FILLER PIC X(2)  VALUE X"0D0A".
          05 FILLER PIC X(17) VALUE "Connection: close".
       01 K-HEAD-400-LEN      BINARY-LONG VALUE 69.
       01 BAD-BODY            PIC X(11) VALUE "bad request".

       PROCEDURE DIVISION.
       MAIN-PARA.
           PERFORM INIT-TABLES
           PERFORM COUNT-CPUS
           PERFORM FORK-WORKERS
           PERFORM OPEN-LISTENER
           PERFORM SERVE-EVENTS UNTIL NOT RUNNING
           STOP RUN.

      *---------------------------------------------------------------
      * start-up
      *---------------------------------------------------------------
       INIT-TABLES.
           PERFORM VARYING MI FROM 1 BY 1 UNTIL MI > 14
               MOVE 13 TO MV
               PERFORM UNTIL MV < 1
                   OR MENU-NAME(MI)(MV:1) NOT = SPACE
                   SUBTRACT 1 FROM MV
               END-PERFORM
               MOVE MV TO MENU-LEN(MI)
           END-PERFORM
           PERFORM VARYING MI FROM 1 BY 1 UNTIL MI > K-NSCH
               MOVE 36 TO MV
               PERFORM UNTIL MV < 1
                   OR SCH-NAME(MI)(MV:1) NOT = SPACE
                   SUBTRACT 1 FROM MV
               END-PERFORM
               MOVE MV TO SCH-LEN(MI)
           END-PERFORM
           CONTINUE.

       COUNT-CPUS.
           MOVE 0 TO NCPU
           CALL "sched_getaffinity" USING BY VALUE K-ZERO
                BY VALUE K-MASK-SIZE BY REFERENCE CPU-MASK
                RETURNING RC
           IF RC = 0
               PERFORM VARYING MI FROM 1 BY 1 UNTIL MI > 128
                   MOVE CPU-BYTE(MI) TO MV
                   MOVE 128 TO MR
                   PERFORM UNTIL MR < 1
                       IF MV >= MR
                           SUBTRACT MR FROM MV
                           ADD 1 TO NCPU
                       END-IF
                       EVALUATE MR
                           WHEN 128 MOVE 64 TO MR
                           WHEN 64  MOVE 32 TO MR
                           WHEN 32  MOVE 16 TO MR
                           WHEN 16  MOVE 8 TO MR
                           WHEN 8   MOVE 4 TO MR
                           WHEN 4   MOVE 2 TO MR
                           WHEN 2   MOVE 1 TO MR
                           WHEN OTHER MOVE 0 TO MR
                       END-EVALUATE
                   END-PERFORM
               END-PERFORM
           END-IF
           IF NCPU < 1
               MOVE 1 TO NCPU
           END-IF.

       FORK-WORKERS.
      *    the first process forks one child per further CPU, and then
      *    serves as well
           MOVE 1 TO WI
           PERFORM UNTIL WI >= NCPU OR IS-CHILD
               CALL "fork" RETURNING RC
               IF RC = 0
                   SET IS-CHILD TO TRUE
               END-IF
               ADD 1 TO WI
           END-PERFORM.

       OPEN-LISTENER.
           CALL "socket" USING BY VALUE K-AF-INET
                BY VALUE K-SOCK-STREAM-NB BY VALUE K-ZERO
                RETURNING LFD
           CALL "setsockopt" USING BY VALUE LFD BY VALUE K-SOL-SOCKET
                BY VALUE K-SO-REUSEADDR BY REFERENCE INT-ONE
                BY VALUE K-OPTLEN RETURNING RC
           CALL "setsockopt" USING BY VALUE LFD BY VALUE K-SOL-SOCKET
                BY VALUE K-SO-REUSEPORT BY REFERENCE INT-ONE
                BY VALUE K-OPTLEN RETURNING RC
      *    accepted sockets inherit TCP_NODELAY from their listener
           CALL "setsockopt" USING BY VALUE LFD BY VALUE K-IPPROTO-TCP
                BY VALUE K-TCP-NODELAY BY REFERENCE INT-ONE
                BY VALUE K-OPTLEN RETURNING RC
           CALL "bind" USING BY VALUE LFD BY REFERENCE LISTEN-ADDR
                BY VALUE K-ADDRLEN RETURNING RC
           IF RC NOT = 0
               DISPLAY "pot: cannot bind port 8080"
               STOP RUN
           END-IF
           CALL "listen" USING BY VALUE LFD BY VALUE K-BACKLOG
                RETURNING RC
           CALL "epoll_create1" USING BY VALUE K-ZERO RETURNING EPFD
           MOVE LFD TO EVI-FD
           CALL "epoll_ctl" USING BY VALUE EPFD BY VALUE K-EPOLL-ADD
                BY VALUE LFD BY REFERENCE EV-IN RETURNING RC.

      *---------------------------------------------------------------
      * the event loop
      *---------------------------------------------------------------
       SERVE-EVENTS.
           CALL "epoll_wait" USING BY VALUE EPFD BY REFERENCE EVENTS
                BY VALUE K-MAXEV BY VALUE K-FOREVER RETURNING NEV
           PERFORM VARYING EI FROM 1 BY 1 UNTIL EI > NEV
               MOVE EV-FD(EI) TO SFD
               IF SFD = LFD
                   PERFORM ACCEPT-SOME
               ELSE
                   PERFORM SERVE-CONN
               END-IF
           END-PERFORM.

       ACCEPT-SOME.
           MOVE 0 TO AK
           PERFORM UNTIL AK >= 4
               CALL "accept4" USING BY VALUE LFD BY VALUE K-ZERO
                    BY VALUE K-ZERO BY VALUE K-NONBLOCK
                    RETURNING NFD
               IF NFD < 0
                   MOVE 4 TO AK
               ELSE
                   ADD 1 TO AK
                   IF NFD >= K-MAXFD
                       CALL "close" USING BY VALUE NFD RETURNING RC
                   ELSE
                       MOVE NFD TO CX
                       ADD 1 TO CX
                       MOVE 0 TO C-LEN(CX)
                       MOVE NFD TO EVI-FD
                       CALL "epoll_ctl" USING BY VALUE EPFD
                            BY VALUE K-EPOLL-ADD BY VALUE NFD
                            BY REFERENCE EV-IN RETURNING RC
                   END-IF
               END-IF
           END-PERFORM.

       SERVE-CONN.
           MOVE SFD TO CX
           ADD 1 TO CX
           MOVE C-LEN(CX) TO WLEN
           IF WLEN > 0
               MOVE C-BUF(CX)(1:WLEN) TO WB(1:WLEN)
           END-IF
           MOVE K-WB-SIZE TO AVAIL
           SUBTRACT WLEN FROM AVAIL
           MOVE WLEN TO WPOS
           ADD 1 TO WPOS
           CALL "recv" USING BY VALUE SFD BY REFERENCE WB(WPOS:AVAIL)
                BY VALUE AVAIL BY VALUE K-ZERO RETURNING NREAD
           IF NREAD > 0
               ADD NREAD TO WLEN
               PERFORM ANSWER-ALL
           ELSE
      *        0 is the peer's close; -1 with EPOLLERR or EPOLLHUP is
      *        an error, and -1 without them is a spurious wake
               IF NREAD = 0 OR EV-MASK(EI) >= 8
                   PERFORM CLOSE-CONN
               END-IF
           END-IF.

       CLOSE-CONN.
           CALL "close" USING BY VALUE SFD RETURNING RC
           MOVE 0 TO C-LEN(CX).

      *---------------------------------------------------------------
      * every whole request in WB(1:WLEN), answered in order
      *---------------------------------------------------------------
       ANSWER-ALL.
      *    a sentinel LF after the data ends every scan
           MOVE LF-CHAR TO WB(WLEN + 1:1)
           MOVE 1 TO RS
           MOVE 0 TO OLEN
           MOVE "N" TO CLOSE-FLAG
           MOVE "Y" TO MORE-FLAG
           PERFORM UNTIL MORE-FLAG = "N"
               PERFORM PARSE-ONE
               EVALUATE PSTATE
                   WHEN "D"
                       PERFORM BUILD-ANSWER
                       IF RS > WLEN OR CLOSE-FLAG = "Y"
                           MOVE "N" TO MORE-FLAG
                       END-IF
                       IF OLEN > K-OB-FLUSH
                           PERFORM SEND-OUT
                       END-IF
                   WHEN "X"
                       PERFORM BUILD-BAD
                       MOVE "Y" TO CLOSE-FLAG
                       MOVE "N" TO MORE-FLAG
                   WHEN OTHER
                       MOVE "N" TO MORE-FLAG
               END-EVALUATE
           END-PERFORM
           IF OLEN > 0
               PERFORM SEND-OUT
           END-IF
           IF CLOSE-FLAG = "Y"
               PERFORM CLOSE-CONN
           ELSE
               MOVE WLEN TO REM
               SUBTRACT RS FROM REM
               ADD 1 TO REM
               IF REM > K-HOLD-SIZE
                   PERFORM CLOSE-CONN
               ELSE
                   IF REM > 0
                       MOVE WB(RS:REM) TO C-BUF(CX)(1:REM)
                   END-IF
                   MOVE REM TO C-LEN(CX)
               END-IF
           END-IF.

       SEND-OUT.
           MOVE 1 TO SPOS
           PERFORM UNTIL SPOS > OLEN
               MOVE OLEN TO SLEFT
               SUBTRACT SPOS FROM SLEFT
               ADD 1 TO SLEFT
               CALL "send" USING BY VALUE SFD
                    BY REFERENCE OB(SPOS:SLEFT) BY VALUE SLEFT
                    BY VALUE K-NOSIGNAL RETURNING NSENT
               IF NSENT > 0
                   ADD NSENT TO SPOS
               ELSE
                   MOVE "Y" TO CLOSE-FLAG
                   MOVE OLEN TO SPOS
                   ADD 1 TO SPOS
               END-IF
           END-PERFORM
           MOVE 0 TO OLEN.

      *---------------------------------------------------------------
      * one request from RS: PSTATE D (done, RS moved past it),
      * I (not all there yet) or X (not a request this pot answers)
      *---------------------------------------------------------------
       PARSE-ONE.
           MOVE "I" TO PSTATE
           MOVE RS TO Q
      *    the method, up to its space
           PERFORM UNTIL WB(Q:1) = SPACE OR WB(Q:1) = LF-CHAR
               ADD 1 TO Q
           END-PERFORM
           IF Q > WLEN
               EXIT PARAGRAPH
           END-IF
           IF WB(Q:1) = LF-CHAR
               MOVE "X" TO PSTATE
               EXIT PARAGRAPH
           END-IF
      *    the target, up to its space
           ADD 1 TO Q
           MOVE Q TO T1
           PERFORM UNTIL WB(Q:1) = SPACE OR WB(Q:1) = LF-CHAR
               ADD 1 TO Q
           END-PERFORM
           IF Q > WLEN
               EXIT PARAGRAPH
           END-IF
           IF WB(Q:1) = LF-CHAR
               MOVE "X" TO PSTATE
               EXIT PARAGRAPH
           END-IF
           MOVE Q TO T2
      *    the rest of the request line
           PERFORM UNTIL WB(Q:1) = LF-CHAR
               ADD 1 TO Q
           END-PERFORM
           IF Q > WLEN
               EXIT PARAGRAPH
           END-IF
      *    the headers, a line at a time
           MOVE 0 TO CL
           MOVE 0 TO AA-S
           MOVE 0 TO AA-E
           MOVE Q TO H
           ADD 1 TO H
           MOVE "H" TO PSTATE
           PERFORM UNTIL PSTATE NOT = "H"
               PERFORM PARSE-HEADER
           END-PERFORM
           IF PSTATE NOT = "B"
               EXIT PARAGRAPH
           END-IF
      *    the body: Content-Length bytes from BS
           MOVE BS TO E
           ADD CL TO E
           SUBTRACT 1 FROM E
           IF E > WLEN
               MOVE "I" TO PSTATE
               EXIT PARAGRAPH
           END-IF
           MOVE "N" TO STOP-FLAG
           IF CL >= 4
               IF WB(BS:4) = "stop"
                   MOVE "Y" TO STOP-FLAG
               END-IF
           END-IF
           MOVE E TO RS
           ADD 1 TO RS
           PERFORM PARSE-TARGET
           IF TARGET-OK = "N"
               MOVE "X" TO PSTATE
           ELSE
               MOVE "D" TO PSTATE
           END-IF.

       PARSE-HEADER.
           IF H > WLEN
               MOVE "I" TO PSTATE
               EXIT PARAGRAPH
           END-IF
      *    an empty line ends the head
           IF WB(H:1) = CR-CHAR
               IF H >= WLEN
                   MOVE "I" TO PSTATE
               ELSE
                   MOVE H TO BS
                   ADD 2 TO BS
                   MOVE "B" TO PSTATE
               END-IF
               EXIT PARAGRAPH
           END-IF
           IF WB(H:1) = LF-CHAR
               MOVE H TO BS
               ADD 1 TO BS
               MOVE "B" TO PSTATE
               EXIT PARAGRAPH
           END-IF
           MOVE H TO E
           PERFORM UNTIL WB(E:1) = LF-CHAR
               ADD 1 TO E
           END-PERFORM
           IF E > WLEN
               MOVE "I" TO PSTATE
               EXIT PARAGRAPH
           END-IF
      *    LE is the line's last byte, without its CR
           MOVE E TO LE
           SUBTRACT 1 FROM LE
           IF WB(LE:1) = CR-CHAR
               SUBTRACT 1 FROM LE
           END-IF
           MOVE LE TO LL
           SUBTRACT H FROM LL
           ADD 1 TO LL
           EVALUATE WB(H:1)
               WHEN "A"
               WHEN "a"
                   IF LL >= 17
                       PERFORM HEADER-ADDITIONS
                   END-IF
               WHEN "C"
               WHEN "c"
                   IF LL >= 15
                       PERFORM HEADER-C
                   END-IF
               WHEN OTHER
                   CONTINUE
           END-EVALUATE
           MOVE E TO H
           ADD 1 TO H.

       HEADER-ADDITIONS.
           MOVE WB(H:17) TO HN
           IF HN NOT = "Accept-Additions:"
               INSPECT HN CONVERTING "abcdefghijklmnopqrstuvwxyz"
                                  TO "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
               IF HN NOT = "ACCEPT-ADDITIONS:"
                   EXIT PARAGRAPH
               END-IF
           END-IF
           MOVE H TO AA-S
           ADD 17 TO AA-S
           MOVE LE TO AA-E.

       HEADER-C.
      *    the usual spellings first, then any case
           IF WB(H:13) = "Content-Type:"
               EXIT PARAGRAPH
           END-IF
           IF WB(H:15) = "Content-Length:"
               MOVE "CONTENT-LENGTH:" TO HN
           ELSE
               MOVE WB(H:15) TO HN
               INSPECT HN CONVERTING "abcdefghijklmnopqrstuvwxyz"
                                  TO "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
           END-IF
           IF HN(1:15) = "CONTENT-LENGTH:"
               MOVE H TO P
               ADD 15 TO P
               PERFORM UNTIL P > LE
                   OR (WB(P:1) NOT = SPACE AND WB(P:1) NOT = TAB-CHAR)
                   ADD 1 TO P
               END-PERFORM
               MOVE 0 TO CL
               PERFORM UNTIL P > LE
                   OR WB(P:1) < "0" OR WB(P:1) > "9"
                   MOVE WB(P:1) TO BYTE-X
                   MOVE BYTE-N TO DGT
                   SUBTRACT 48 FROM DGT
      *            CL times 10, plus the digit
                   MOVE CL TO MV
                   ADD CL TO CL
                   ADD CL TO CL
                   ADD MV TO CL
                   ADD CL TO CL
                   ADD DGT TO CL
                   ADD 1 TO P
               END-PERFORM
               EXIT PARAGRAPH
           END-IF
           IF LL >= 16 AND HN(1:11) = "CONNECTION:"
               MOVE H TO P
               ADD 11 TO P
               PERFORM UNTIL P > LE
                   OR (WB(P:1) NOT = SPACE AND WB(P:1) NOT = TAB-CHAR)
                   ADD 1 TO P
               END-PERFORM
               IF P <= LE
                   IF WB(P:1) = "c" OR WB(P:1) = "C"
                       MOVE "Y" TO CLOSE-FLAG
                   END-IF
               END-IF
           END-IF.

      *---------------------------------------------------------------
      * the target: /pot-N, or <coffee scheme>://<host>/pot-N
      *---------------------------------------------------------------
       PARSE-TARGET.
           MOVE "N" TO TARGET-OK
           MOVE T1 TO PP
           IF WB(T1:1) NOT = "/"
      *        the scheme runs to "://"
               MOVE T1 TO P
               PERFORM UNTIL P >= T2 OR WB(P:1) = ":"
                   ADD 1 TO P
               END-PERFORM
               MOVE P TO SL
               SUBTRACT T1 FROM SL
               ADD 3 TO P
               IF P > T2 OR SL < 1
                   EXIT PARAGRAPH
               END-IF
               SUBTRACT 3 FROM P
               IF WB(P:3) NOT = "://"
                   EXIT PARAGRAPH
               END-IF
               MOVE "N" TO FOUND-FLAG
               PERFORM VARYING SI FROM 1 BY 1
                       UNTIL SI > K-NSCH OR FOUND-FLAG = "Y"
                   IF SCH-LEN(SI) = SL
                       IF WB(T1:SL) = SCH-NAME(SI)(1:SL)
                           MOVE "Y" TO FOUND-FLAG
                       END-IF
                   END-IF
               END-PERFORM
               IF FOUND-FLAG = "N"
                   EXIT PARAGRAPH
               END-IF
      *        then the authority, up to the path's "/"
               ADD 3 TO P
               PERFORM UNTIL P >= T2 OR WB(P:1) = "/"
                   ADD 1 TO P
               END-PERFORM
               MOVE P TO PP
           END-IF
      *    "/pot-" and at least one digit
           MOVE T2 TO TL
           SUBTRACT PP FROM TL
           IF TL < 6
               EXIT PARAGRAPH
           END-IF
           IF WB(PP:5) NOT = "/pot-"
               EXIT PARAGRAPH
           END-IF
           MOVE "Y" TO TEAPOT-FLAG
           ADD 5 TO PP
           PERFORM UNTIL PP >= T2
               IF WB(PP:1) < "0" OR WB(PP:1) > "9"
                   EXIT PARAGRAPH
               END-IF
               IF WB(PP:1) NOT = "0"
                   MOVE "N" TO TEAPOT-FLAG
               END-IF
               ADD 1 TO PP
           END-PERFORM
           MOVE "Y" TO TARGET-OK.

      *---------------------------------------------------------------
      * the answer
      *---------------------------------------------------------------
       BUILD-ANSWER.
           MOVE OLEN TO OPOS
           ADD 1 TO OPOS
      *    pot-0 is a teapot, whatever else the request asks for
           IF TEAPOT-FLAG = "Y"
               MOVE HEAD-418 TO OB(OPOS:K-HEAD-418-LEN)
               ADD K-HEAD-418-LEN TO OLEN
               MOVE 15 TO BLEN
               MOVE TEAPOT-BODY TO BODY(1:15)
               PERFORM PUT-LENGTH-AND-BODY
               EXIT PARAGRAPH
           END-IF
           PERFORM PARSE-ADDITIONS
           IF OFFMENU-FLAG = "Y"
               MOVE HEAD-406 TO OB(OPOS:K-HEAD-406-LEN)
               ADD K-HEAD-406-LEN TO OLEN
      *        the menu in the RFC's order, joined by ", " for
      *        this answer
               MOVE 0 TO BLEN
               PERFORM VARYING KM FROM 1 BY 1 UNTIL KM > 14
                   IF KM > 1
                       MOVE ", " TO BODY(BLEN + 1:2)
                       ADD 2 TO BLEN
                   END-IF
                   MOVE MENU-LEN(KM) TO MV
                   MOVE MENU-NAME(KM)(1:MV) TO BODY(BLEN + 1:MV)
                   ADD MV TO BLEN
               END-PERFORM
               PERFORM PUT-LENGTH-AND-BODY
               EXIT PARAGRAPH
           END-IF
           MOVE HEAD-200 TO OB(OPOS:K-HEAD-200-LEN)
           ADD K-HEAD-200-LEN TO OLEN
           ADD K-HEAD-200-LEN TO OPOS
           IF ALC-FLAG = "Y"
               MOVE SAFE-NO TO OB(OPOS:2)
               ADD 2 TO OLEN
           ELSE
               MOVE SAFE-AWAKE TO OB(OPOS:13)
               ADD 13 TO OLEN
           END-IF
           IF STOP-FLAG = "Y"
               MOVE "stopped" TO BODY(1:7)
               MOVE 7 TO BLEN
           ELSE
               PERFORM BREW-BODY
           END-IF
           PERFORM PUT-LENGTH-AND-BODY.

       BUILD-BAD.
           MOVE OLEN TO OPOS
           ADD 1 TO OPOS
           MOVE HEAD-400 TO OB(OPOS:K-HEAD-400-LEN)
           ADD K-HEAD-400-LEN TO OLEN
           MOVE 11 TO BLEN
           MOVE BAD-BODY TO BODY(1:11)
           PERFORM PUT-LENGTH-AND-BODY.

      *    CRLF "Content-Length: " BLEN CRLF CRLF BODY(1:BLEN)
       PUT-LENGTH-AND-BODY.
           MOVE OLEN TO OPOS
           ADD 1 TO OPOS
           MOVE HEAD-CL TO OB(OPOS:K-HEAD-CL-LEN)
           ADD K-HEAD-CL-LEN TO OPOS
           MOVE BLEN TO MV
           MOVE 0 TO NDIG
           PERFORM UNTIL MV < 100
               SUBTRACT 100 FROM MV
               ADD 1 TO NDIG
           END-PERFORM
           IF NDIG > 0
               ADD 1 TO NDIG
               MOVE DIGITS(NDIG:1) TO OB(OPOS:1)
               ADD 1 TO OPOS
               MOVE 1 TO NDIG
           END-IF
           MOVE 0 TO DGT
           PERFORM UNTIL MV < 10
               SUBTRACT 10 FROM MV
               ADD 1 TO DGT
           END-PERFORM
           IF DGT > 0 OR NDIG > 0
               ADD 1 TO DGT
               MOVE DIGITS(DGT:1) TO OB(OPOS:1)
               ADD 1 TO OPOS
           END-IF
           ADD 1 TO MV
           MOVE DIGITS(MV:1) TO OB(OPOS:1)
           ADD 1 TO OPOS
           MOVE HEAD-END TO OB(OPOS:4)
           ADD 4 TO OPOS
           IF BLEN > 0
               MOVE BODY(1:BLEN) TO OB(OPOS:BLEN)
               ADD BLEN TO OPOS
           END-IF
           MOVE OPOS TO OLEN
           SUBTRACT 1 FROM OLEN.

      *---------------------------------------------------------------
      * Accept-Additions: names, each with an optional ;q= weight
      *---------------------------------------------------------------
       PARSE-ADDITIONS.
           MOVE 0 TO NI
           MOVE "N" TO OFFMENU-FLAG
           MOVE "N" TO ALC-FLAG
           IF AA-S = 0
               EXIT PARAGRAPH
           END-IF
           MOVE AA-S TO P
           PERFORM UNTIL P > AA-E OR OFFMENU-FLAG = "Y"
               PERFORM SKIP-OWS
               IF P <= AA-E
                   IF WB(P:1) = ","
                       ADD 1 TO P
                   ELSE
                       PERFORM PARSE-ITEM
                   END-IF
               END-IF
           END-PERFORM.

       SKIP-OWS.
           PERFORM UNTIL P > AA-E
               OR (WB(P:1) NOT = SPACE AND WB(P:1) NOT = TAB-CHAR)
               ADD 1 TO P
           END-PERFORM.

       PARSE-ITEM.
      *    the name runs to , ; or whitespace
           MOVE P TO NS
           PERFORM UNTIL P > AA-E
               OR WB(P:1) = "," OR WB(P:1) = ";"
               OR WB(P:1) = SPACE OR WB(P:1) = TAB-CHAR
               ADD 1 TO P
           END-PERFORM
           MOVE P TO NL
           SUBTRACT NS FROM NL
           MOVE 1000 TO QV
           PERFORM SKIP-OWS
           PERFORM UNTIL P > AA-E OR WB(P:1) NOT = ";"
               ADD 1 TO P
               PERFORM SKIP-OWS
               IF P <= AA-E
                   IF WB(P:1) = "q" OR WB(P:1) = "Q"
                       ADD 1 TO P
                       PERFORM SKIP-OWS
                       IF P <= AA-E
                           IF WB(P:1) = "="
                               ADD 1 TO P
                               PERFORM SKIP-OWS
                               PERFORM PARSE-QVALUE
                           END-IF
                       END-IF
                   END-IF
               END-IF
      *        skip what is left of this parameter
               PERFORM UNTIL P > AA-E
                   OR WB(P:1) = "," OR WB(P:1) = ";"
                   ADD 1 TO P
               END-PERFORM
           END-PERFORM
      *    look the name up on the menu, by its length first
           MOVE 0 TO KM
           IF NL > 0 AND NL <= 13
               PERFORM VARYING MI FROM 1 BY 1 UNTIL MI > 14 OR KM > 0
                   IF MENU-LEN(MI) = NL
                       IF WB(NS:NL) = MENU-NAME(MI)(1:NL)
                           MOVE MI TO KM
                       END-IF
                   END-IF
               END-PERFORM
           END-IF
           IF KM = 0
               MOVE "Y" TO OFFMENU-FLAG
               EXIT PARAGRAPH
           END-IF
           IF NI < 64
               ADD 1 TO NI
               MOVE KM TO IT-M(NI)
               MOVE QV TO IT-Q(NI)
           END-IF
           IF KM >= K-ALC-FIRST AND QV > 0
               MOVE "Y" TO ALC-FLAG
           END-IF.

      *    a weight in thousandths: 1, 1.0, 0.5, 0.25, 0.125, ...
       PARSE-QVALUE.
           MOVE 0 TO QV
           IF P <= AA-E
               IF WB(P:1) = "1"
                   MOVE 1000 TO QV
                   ADD 1 TO P
               ELSE
                   IF WB(P:1) = "0"
                       ADD 1 TO P
                   END-IF
               END-IF
           END-IF
           IF P <= AA-E
               IF WB(P:1) = "."
                   ADD 1 TO P
                   MOVE 100 TO QW
                   PERFORM UNTIL P > AA-E
                       OR WB(P:1) < "0" OR WB(P:1) > "9"
                       IF QW > 0
                           MOVE WB(P:1) TO BYTE-X
                           MOVE BYTE-N TO QD
                           SUBTRACT 48 FROM QD
      *                    the digit times its weight, 100, 10 or 1
                           PERFORM UNTIL QD < 1
                               ADD QW TO QV
                               SUBTRACT 1 FROM QD
                           END-PERFORM
                           EVALUATE QW
                               WHEN 100 MOVE 10 TO QW
                               WHEN 10  MOVE 1 TO QW
                               WHEN OTHER MOVE 0 TO QW
                           END-EVALUATE
                       END-IF
                       ADD 1 TO P
                   END-PERFORM
               END-IF
           END-IF.

      *---------------------------------------------------------------
      * the cup: additions with q above 0, heaviest first, equal
      * weights in the order they were asked for, joined by ", "
      *---------------------------------------------------------------
       BREW-BODY.
           PERFORM VARYING II FROM 2 BY 1 UNTIL II > NI
               MOVE IT-M(II) TO KM
               MOVE IT-Q(II) TO KQ
               MOVE II TO JJ
               SUBTRACT 1 FROM JJ
               MOVE "Y" TO FOUND-FLAG
               PERFORM UNTIL FOUND-FLAG = "N"
                   IF JJ < 1
                       MOVE "N" TO FOUND-FLAG
                   ELSE
                       IF IT-Q(JJ) >= KQ
                           MOVE "N" TO FOUND-FLAG
                       ELSE
                           MOVE IT-M(JJ) TO IT-M(JJ + 1)
                           MOVE IT-Q(JJ) TO IT-Q(JJ + 1)
                           SUBTRACT 1 FROM JJ
                       END-IF
                   END-IF
               END-PERFORM
               MOVE KM TO IT-M(JJ + 1)
               MOVE KQ TO IT-Q(JJ + 1)
           END-PERFORM
           MOVE 0 TO BLEN
           PERFORM VARYING II FROM 1 BY 1 UNTIL II > NI
               IF IT-Q(II) > 0
                   IF BLEN > 0
                       MOVE ", " TO BODY(BLEN + 1:2)
                       ADD 2 TO BLEN
                   END-IF
                   MOVE IT-M(II) TO KM
                   MOVE MENU-LEN(KM) TO MV
                   IF BLEN + MV <= 1000
                       MOVE MENU-NAME(KM)(1:MV) TO BODY(BLEN + 1:MV)
                       ADD MV TO BLEN
                   END-IF
               END-IF
           END-PERFORM
           IF BLEN = 0
               MOVE "black" TO BODY(1:5)
               MOVE 5 TO BLEN
           END-IF.
