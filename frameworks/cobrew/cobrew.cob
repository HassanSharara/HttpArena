>>SOURCE FORMAT IS FREE
      *> cobrew: an HTCPCP (RFC 2324) coffee pot in COBOL, for the HttpArena
      *> December Hackathon.  One process per CPU, each pinned to its CPU, each
      *> with its own SO_REUSEPORT listener and edge-triggered clients.
      *> Every system call is a CALL into the C library.
       IDENTIFICATION DIVISION.
       PROGRAM-ID. cobrew.

       DATA DIVISION.
       WORKING-STORAGE SECTION.
      *> ---- system constants -------------------------------------------
       01  AF-INET              BINARY-LONG VALUE 2.
       01  SOCK-STREAM          BINARY-LONG VALUE 1.
       01  SOCK-NONBLOCK        BINARY-LONG VALUE 2048.
       01  SOCK-STREAM-NB       BINARY-LONG VALUE 2049.
       01  SOL-SOCKET           BINARY-LONG VALUE 1.
       01  SO-REUSEADDR         BINARY-LONG VALUE 2.
       01  SO-REUSEPORT         BINARY-LONG VALUE 15.
       01  IPPROTO-TCP          BINARY-LONG VALUE 6.
       01  TCP-NODELAY          BINARY-LONG VALUE 1.
       01  EPOLL-CTL-ADD        BINARY-LONG VALUE 1.
       01  EPOLL-CTL-DEL        BINARY-LONG VALUE 2.
       01  EPOLL-CTL-MOD        BINARY-LONG VALUE 3.
       01  EDGE-READ            BINARY-LONG VALUE -2147475455.
       01  EPOLLIN              BINARY-LONG VALUE 1.
       01  EPOLLOUT             BINARY-LONG VALUE 4.
       01  MSG-NOSIGNAL         BINARY-LONG VALUE 16384.
       01  ONE                  BINARY-LONG VALUE 1.
       01  MAX-EVENTS           BINARY-LONG VALUE 256.
       01  ACCEPT-BATCH         BINARY-LONG VALUE 4.
       01  MAX-SOCK               BINARY-LONG VALUE 8191.
       01  PEND-SIZE            BINARY-LONG VALUE 4095.
       01  RB-SIZE              BINARY-LONG VALUE 4096.

      *> sockaddr_in for 0.0.0.0:8080 (port in network byte order)
       01  LISTEN-ADDR.
           05  SA-FAMILY        BINARY-SHORT UNSIGNED VALUE 2.
           05  SA-PORT          PIC X(2) VALUE X"1F90".
           05  SA-ADDR          PIC X(4) VALUE LOW-VALUES.
           05  SA-ZERO          PIC X(8) VALUE LOW-VALUES.

      *> struct epoll_event is packed on x86-64: 4 bytes of events, 8 of data
       01  EV-ONE.
           05  EV1-EVENTS       BINARY-LONG.
           05  EV1-SOCK           BINARY-LONG.
           05  EV1-PAD          BINARY-LONG.
       01  EVENTS.
           05  EV OCCURS 256 TIMES.
               10  EV-EVENTS    BINARY-LONG UNSIGNED.
               10  EV-SOCK        BINARY-LONG.
               10  EV-PAD       BINARY-LONG.

      *> the CPUs this process may run on, and one CPU's mask for pinning
       01  CPU-MASK.
           05  CPU-BYTE         PIC X OCCURS 128 TIMES.
       01  PIN-MASK.
           05  PIN-BYTE         PIC X OCCURS 128 TIMES.
       01  BYTE-X               PIC X.
       01  BYTE-N REDEFINES BYTE-X BINARY-CHAR UNSIGNED.
       01  BIT-VAL              BINARY-LONG.
       01  CPU-LIST.
           05  CPU-ID           BINARY-LONG OCCURS 1024 TIMES.
       01  CPU-COUNT            BINARY-LONG VALUE 0.
       01  WORKER               BINARY-LONG VALUE 1.
       01  CHILD-PID            BINARY-LONG.
       01  BI                   BINARY-LONG.
       01  BJ                   BINARY-LONG.
       01  BQ                   BINARY-LONG.
       01  BR                   BINARY-LONG.

      *> ---- descriptors and loop state -----------------------------------
       01  LISTEN-SOCK            BINARY-LONG.
       01  STOP-SIGNALS         PIC X(128).
       01  STOP-FD              BINARY-LONG.
       01  EPOLL-SOCK             BINARY-LONG.
       01  RC                   BINARY-LONG.
      *> a CALL returns into a POINTER: cobc then stores the C result as it
      *> is, where RETURNING a binary item goes through libcob's cob_set_int.
      *> CALL-INT, its low half, is the C function's int.
       01  CALL-RET             USAGE POINTER.
       01  CALL-INT REDEFINES CALL-RET BINARY-LONG.
       01  SYS-RECVFROM         BINARY-LONG VALUE 45.
       01  SYS-SENDTO           BINARY-LONG VALUE 44.
       01  SYS-EPOLL-WAIT       BINARY-LONG VALUE 232.
       01  NEV                  BINARY-LONG.
       01  EI                   BINARY-LONG.
       01  SOCK                   BINARY-LONG.
       01  FX                   BINARY-LONG.
       01  NEW-SOCK               BINARY-LONG.
       01  AI                   BINARY-LONG.
       01  CLOSE-IT             BINARY-LONG.
       01  WANT-CLOSE           BINARY-LONG.

      *> ---- per-connection leftovers: a request not all read yet, and an
      *>      answer the socket could not take yet (both rare) -------------
       01  PEND-TABLE.
           05  PEND OCCURS 8192 TIMES.
               10  PEND-LEN     BINARY-LONG.
               10  OUT-LEN      BINARY-LONG.
               10  OUT-CLOSE    BINARY-LONG.
               10  OUT-OFF      BINARY-LONG.
               10  OUT-PTR      USAGE POINTER.
      *> Keep rarely accessed payloads out of the hot descriptor table.
       01  PARTIAL-REQUESTS.
           05  PEND-BUF         PIC X(4095) OCCURS 8192 TIMES.
       01  HELD                 PIC X(131072) BASED.

      *> ---- the read buffer and the write buffer --------------------------
       01  RB                   PIC X(4101).
      *> Linux amd64 is little-endian. Unsigned low-word subtraction
      *> modulo 2**32 gives the exact offset in this 4 KiB buffer.
       01  RB-ADDRESS           USAGE POINTER.
       01  RB-BASE REDEFINES RB-ADDRESS BINARY-LONG UNSIGNED.
       01  OFFSET-BASE          BINARY-LONG UNSIGNED.
       01  FOUND-ADDRESS        USAGE POINTER.
       01  FOUND-POS REDEFINES FOUND-ADDRESS BINARY-LONG UNSIGNED.
       01  RL                   BINARY-LONG.
       01  RN                   BINARY-LONG.
       01  WB                   PIC X(131072).
       01  WL                   BINARY-LONG.
       01  SENT                 BINARY-LONG.
       01  REST                 BINARY-LONG.

      *> ---- parsing a request ---------------------------------------------
       01  P                    BINARY-LONG.
       01  P-OFFSET REDEFINES P BINARY-LONG UNSIGNED.
       01  S                    BINARY-LONG.
       01  Q                    BINARY-LONG.
       01  LS                   BINARY-LONG.
       01  LE                   BINARY-LONG.
       01  NE                   BINARY-LONG.
       01  NL                   BINARY-LONG.
       01  VS                   BINARY-LONG.
       01  VE                   BINARY-LONG.
       01  T                    BINARY-LONG.
       01  TS                   BINARY-LONG.
       01  TE                   BINARY-LONG.
       01  TL                   BINARY-LONG.
       01  HDR-END              BINARY-LONG.
       01  CLEN                 BINARY-LONG.
       01  BODY-START           BINARY-LONG.
       01  REQ-END              BINARY-LONG.
       01  HTTP10               BINARY-LONG.
       01  KEEP-ALIVE           BINARY-LONG.
       01  CONN-CLOSE           BINARY-LONG.
       01  HAVE-CT              BINARY-LONG.
       01  CT-OK                BINARY-LONG.
      *> Each field occupies at least 18 bytes, so 256 slots cover 4 KiB.
       01  ADD-FIELDS.
           05  ADD-RANGE OCCURS 256 TIMES.
               10  ADD-S        BINARY-LONG.
               10  ADD-E        BINARY-LONG.
       01  ADD-COUNT            BINARY-LONG.
       01  ADD-INDEX            BINARY-LONG.
       01  BAD                  BINARY-LONG.
       01  STATUS-CODE          BINARY-LONG.
       01  POT-ZERO             BINARY-LONG.
       01  IS-STOP              BINARY-LONG.
       01  INCOMPLETE           BINARY-LONG.
       01  DIGIT                BINARY-LONG.
       01  FIELD-KNOWN          BINARY-LONG.
       01  NAME-WORK            PIC X(32).
       01  CHN                  BINARY-LONG VALUE 0.
       01  CHX REDEFINES CHN    PIC X.

      *> ---- Accept-Additions ----------------------------------------------
       01  NADD                 BINARY-LONG.
       01  ADDS.
           05  ADD-ENT OCCURS 64 TIMES.
               10  ADD-ITEM     BINARY-LONG.
               10  ADD-Q        BINARY-LONG.
       01  IS-ST                BINARY-LONG.
       01  IS-EN                BINARY-LONG.
       01  NM-S                 BINARY-LONG.
       01  NM-E                 BINARY-LONG.
       01  NM-L                 BINARY-LONG.
       01  ITEM                 BINARY-LONG.
       01  QV                   BINARY-LONG.
       01  OFF-MENU             BINARY-LONG.
       01  UNSAFE               BINARY-LONG.
       01  K                    BINARY-LONG.
       01  J                    BINARY-LONG.
       01  KEY-ITEM             BINARY-LONG.
       01  KEY-Q                BINARY-LONG.
      *> a weight's digits in billionths: FRAC-W(place, digit + 1)
       01  FRAC-TABLE.
           05  FRAC-PLACE OCCURS 9 TIMES.
               10  FRAC-W       BINARY-LONG OCCURS 10 TIMES.

      *> ---- constants for the hot path (MOVE of a literal calls libcob)
       01  K-M1                 BINARY-LONG VALUE -1.
       01  K-0                  BINARY-LONG VALUE 0.
       01  K-1                  BINARY-LONG VALUE 1.
       01  K-2                  BINARY-LONG VALUE 2.
       01  K-3                  BINARY-LONG VALUE 3.
       01  K-4                  BINARY-LONG VALUE 4.
       01  K-5                  BINARY-LONG VALUE 5.
       01  K-6                  BINARY-LONG VALUE 6.
       01  K-7                  BINARY-LONG VALUE 7.
       01  K-8                  BINARY-LONG VALUE 8.
       01  K-9                  BINARY-LONG VALUE 9.
       01  K-10                 BINARY-LONG VALUE 10.
       01  K-11                 BINARY-LONG VALUE 11.
       01  K-12                 BINARY-LONG VALUE 12.
       01  K-13                 BINARY-LONG VALUE 13.
       01  K-14                 BINARY-LONG VALUE 14.
       01  K-15                 BINARY-LONG VALUE 15.
       01  K-16                 BINARY-LONG VALUE 16.
       01  K-19                 BINARY-LONG VALUE 19.
       01  K-21                 BINARY-LONG VALUE 21.
       01  K-22                 BINARY-LONG VALUE 22.
       01  K-23                 BINARY-LONG VALUE 23.
       01  K-26                 BINARY-LONG VALUE 26.
       01  K-35                 BINARY-LONG VALUE 35.
       01  K-48                 BINARY-LONG VALUE 48.
       01  K-400                BINARY-LONG VALUE 400.
       01  K-404                BINARY-LONG VALUE 404.
       01  K-405                BINARY-LONG VALUE 405.
       01  K-413                BINARY-LONG VALUE 413.
       01  K-415                BINARY-LONG VALUE 415.
       01  K-431                BINARY-LONG VALUE 431.
       01  K-501                BINARY-LONG VALUE 501.
       01  K-100000000          BINARY-LONG VALUE 100000000.
       01  K-1000000000         BINARY-LONG VALUE 1000000000.
       01  LIT-BLACK            PIC X(5) VALUE "black".
       01  LIT-STOPPED          PIC X(7) VALUE "stopped".
       01  LIT-COMMA            PIC X(2) VALUE ", ".
       01  LIT-STOUT            PIC X(15) VALUE "short and stout".
       01  LIT-LF               PIC X VALUE X"0A".

      *> ---- the menu, in RFC 2324's order ----------------------------------
       01  MENU-DATA.
           05  FILLER PIC X(13) VALUE "Cream".
           05  FILLER PIC X(13) VALUE "Half-and-half".
           05  FILLER PIC X(13) VALUE "Whole-milk".
           05  FILLER PIC X(13) VALUE "Part-Skim".
           05  FILLER PIC X(13) VALUE "Skim".
           05  FILLER PIC X(13) VALUE "Non-Dairy".
           05  FILLER PIC X(13) VALUE "Vanilla".
           05  FILLER PIC X(13) VALUE "Almond".
           05  FILLER PIC X(13) VALUE "Raspberry".
           05  FILLER PIC X(13) VALUE "Chocolate".
           05  FILLER PIC X(13) VALUE "Whisky".
           05  FILLER PIC X(13) VALUE "Rum".
           05  FILLER PIC X(13) VALUE "Kahlua".
           05  FILLER PIC X(13) VALUE "Aquavit".
       01  MENU-TABLE REDEFINES MENU-DATA.
           05  MENU-NAME PIC X(13) OCCURS 14 TIMES.
       01  MENU-LENS.
           05  MENU-LEN BINARY-LONG OCCURS 14 TIMES.

      *> ---- answers -------------------------------------------------------
       01  H200-SAFE.
           05  FILLER PIC X(15) VALUE "HTTP/1.1 200 OK".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(24) VALUE "Content-Type: text/plain".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(19) VALUE "Safe: if-user-awake".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(16) VALUE "Content-Length: ".
       01  H200-NO.
           05  FILLER PIC X(15) VALUE "HTTP/1.1 200 OK".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(24) VALUE "Content-Type: text/plain".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(8) VALUE "Safe: no".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(16) VALUE "Content-Length: ".
       01  H418.
           05  FILLER PIC X(25) VALUE "HTTP/1.1 418 I'm a teapot".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(24) VALUE "Content-Type: text/plain".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(16) VALUE "Content-Length: ".
       01  H406.
           05  FILLER PIC X(27) VALUE "HTTP/1.1 406 Not Acceptable".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(24) VALUE "Content-Type: text/plain".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(16) VALUE "Content-Length: ".
       01  H-ERR-1              PIC X(9) VALUE "HTTP/1.1 ".
       01  H-ERR-2.
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(24) VALUE "Content-Type: text/plain".
           05  FILLER PIC X(2) VALUE X"0D0A".
           05  FILLER PIC X(16) VALUE "Content-Length: ".
       01  H-CLOSE.
           05  FILLER PIC X(17) VALUE "Connection: close".
           05  FILLER PIC X(2) VALUE X"0D0A".
       01  CRLF                 PIC X(2) VALUE X"0D0A".
       01  ERR-TEXT             PIC X(40).
       01  ERR-LEN              BINARY-LONG.
       01  BODY                 PIC X(960).
       01  BODY-LEN             BINARY-LONG.
      *> Content-Length is written digit by digit for each answer
       01  LEN-REST             BINARY-LONG.
       01  LEN-HUND             BINARY-LONG.
       01  LEN-TENS             BINARY-LONG.
       01  DIGN                 BINARY-LONG VALUE 0.
       01  DIGX REDEFINES DIGN  PIC X.

      *> ---- the 23 coffee schemes, byte for byte ---------------------------
       01  SCHEME-DATA.
           05  FILLER PIC X(48) VALUE "koffie".
           05  FILLER PIC X(48) VALUE "q%C3%A6hv%C3%A6".
           05  FILLER PIC X(48) VALUE "%D9%82%D9%87%D9%88%D8%A9".
           05  FILLER PIC X(48) VALUE "akeita".
           05  FILLER PIC X(48) VALUE "koffee".
           05  FILLER PIC X(48) VALUE "kahva".
           05  FILLER PIC X(48) VALUE "kafe".
           05  FILLER PIC X(48) VALUE "caf%C3%E8".
           05  FILLER PIC X(48) VALUE "%E5%92%96%E5%95%A1".
           05  FILLER PIC X(48) VALUE "kava".
           05  FILLER PIC X(48) VALUE "k%C3%A1va".
           05  FILLER PIC X(48) VALUE "kaffe".
           05  FILLER PIC X(48) VALUE "coffee".
           05  FILLER PIC X(48) VALUE "kafo".
           05  FILLER PIC X(48) VALUE "kohv".
           05  FILLER PIC X(48) VALUE "kahvi".
           05  FILLER PIC X(48) VALUE "%4Baffee".
           05  FILLER PIC X(48) VALUE "%CE%BA%CE%B1%CF%86%CE%AD".
           05  FILLER PIC X(48) VALUE "%E0%A4%95%E0%A5%8C%E0%A4%AB%E0%A5%80".
           05  FILLER PIC X(48) VALUE "%E3%82%B3%E3%83%BC%E3%83%92%E3%83%BC".
           05  FILLER PIC X(48) VALUE "%EC%BB%A4%ED%94%BC".
           05  FILLER PIC X(48) VALUE "%D0%BA%D0%BE%D1%84%D0%B5".
           05  FILLER PIC X(48) VALUE "%E0%B8%81%E0%B8%B2%E0%B9%81%E0%B8%9F".
       01  SCHEME-TABLE REDEFINES SCHEME-DATA.
           05  SCHEME-NAME PIC X(48) OCCURS 23 TIMES.
       01  SCHEME-LENS.
           05  SCHEME-LEN BINARY-LONG OCCURS 23 TIMES.
       01  SCHEME-OK            BINARY-LONG.

       PROCEDURE DIVISION.
       MAIN-LINE.
           SET RB-ADDRESS TO ADDRESS OF RB
           MOVE RB-BASE TO OFFSET-BASE
           SUBTRACT 1 FROM OFFSET-BASE
           PERFORM SET-UP-TABLES
           PERFORM COUNT-CPUS
           PERFORM START-WORKERS
           PERFORM OPEN-LISTENER
           PERFORM WATCH-STOP
           PERFORM EVENT-LOOP
           STOP RUN.

      *> ================================================================
      *> start-up
      *> ================================================================
       SET-UP-TABLES.
           PERFORM VARYING BI FROM K-1 BY 1 UNTIL BI > 14
               MOVE K-13 TO BJ
               PERFORM UNTIL MENU-NAME(BI)(BJ:1) NOT = SPACE
                   SUBTRACT 1 FROM BJ
               END-PERFORM
               MOVE BJ TO MENU-LEN(BI)
           END-PERFORM
           PERFORM VARYING BI FROM K-1 BY 1 UNTIL BI > 23
               MOVE K-48 TO BJ
               PERFORM UNTIL SCHEME-NAME(BI)(BJ:1) NOT = SPACE
                   SUBTRACT 1 FROM BJ
               END-PERFORM
               MOVE BJ TO SCHEME-LEN(BI)
           END-PERFORM
      *>   FRAC-W(place, d + 1) = d * 10 ** (9 - place)
           MOVE K-100000000 TO BQ
           PERFORM VARYING BI FROM K-1 BY 1 UNTIL BI > 9
               MOVE K-0 TO BR
               PERFORM VARYING BJ FROM K-1 BY 1 UNTIL BJ > 10
                   MOVE BR TO FRAC-W(BI, BJ)
                   ADD BQ TO BR
               END-PERFORM
               DIVIDE BQ BY 10 GIVING BQ
           END-PERFORM
           MOVE LOW-VALUES TO PEND-TABLE.

       COUNT-CPUS.
           MOVE LOW-VALUES TO CPU-MASK
           CALL "sched_getaffinity" USING BY VALUE 0 BY VALUE 128
               BY REFERENCE CPU-MASK RETURNING CALL-RET
           MOVE CALL-INT TO RC
           MOVE K-0 TO CPU-COUNT
      *>   the C library's version answers 0 when it worked
           IF RC >= 0
               PERFORM VARYING BI FROM K-1 BY 1 UNTIL BI > 128
                   MOVE CPU-BYTE(BI) TO BYTE-X
                   MOVE K-1 TO BIT-VAL
                   PERFORM VARYING BJ FROM K-0 BY 1 UNTIL BJ > 7
                       DIVIDE BYTE-N BY BIT-VAL GIVING BQ
                       DIVIDE BQ BY 2 GIVING BR REMAINDER BR
                       IF BR = 1
                           ADD 1 TO CPU-COUNT
                           COMPUTE CPU-ID(CPU-COUNT) = (BI - 1) * 8 + BJ
                       END-IF
                       MULTIPLY 2 BY BIT-VAL
                   END-PERFORM
               END-PERFORM
           END-IF
           IF CPU-COUNT < 1
               MOVE K-1 TO CPU-COUNT
               MOVE K-M1 TO CPU-ID(1)
           END-IF.

      *> one worker per CPU: the first process forks the others, then each
      *> pins itself to its own CPU
       START-WORKERS.
           MOVE K-1 TO WORKER
           PERFORM VARYING BI FROM K-2 BY 1 UNTIL BI > CPU-COUNT
               CALL "fork" RETURNING CHILD-PID
               IF CHILD-PID = 0
                   MOVE BI TO WORKER
                   MOVE CPU-COUNT TO BI
               END-IF
           END-PERFORM
           IF CPU-ID(WORKER) >= 0 AND CPU-COUNT > 1
               MOVE LOW-VALUES TO PIN-MASK
               DIVIDE CPU-ID(WORKER) BY 8 GIVING BQ REMAINDER BR
               ADD 1 TO BQ
               MOVE K-1 TO BIT-VAL
               PERFORM BR TIMES
                   MULTIPLY 2 BY BIT-VAL
               END-PERFORM
               MOVE BIT-VAL TO BYTE-N
               MOVE BYTE-X TO PIN-BYTE(BQ)
               CALL "sched_setaffinity" USING BY VALUE 0 BY VALUE 128
                   BY REFERENCE PIN-MASK RETURNING CALL-RET
           END-IF.

       OPEN-LISTENER.
           CALL "socket" USING BY VALUE AF-INET BY VALUE SOCK-STREAM-NB
               BY VALUE 0 RETURNING LISTEN-SOCK
           IF LISTEN-SOCK < 0
               DISPLAY "cobrew: socket failed" UPON SYSERR
               STOP RUN
           END-IF
           CALL "setsockopt" USING BY VALUE LISTEN-SOCK BY VALUE SOL-SOCKET
               BY VALUE SO-REUSEADDR BY REFERENCE ONE BY VALUE 4
               RETURNING CALL-RET
           CALL "setsockopt" USING BY VALUE LISTEN-SOCK BY VALUE SOL-SOCKET
               BY VALUE SO-REUSEPORT BY REFERENCE ONE BY VALUE 4
               RETURNING CALL-RET
           CALL "setsockopt" USING BY VALUE LISTEN-SOCK BY VALUE IPPROTO-TCP
               BY VALUE TCP-NODELAY BY REFERENCE ONE BY VALUE 4
               RETURNING CALL-RET
           CALL "bind" USING BY VALUE LISTEN-SOCK BY REFERENCE LISTEN-ADDR
               BY VALUE 16 RETURNING CALL-RET
           MOVE CALL-INT TO RC
           IF RC < 0
               DISPLAY "cobrew: bind to port 8080 failed" UPON SYSERR
               STOP RUN
           END-IF
           CALL "listen" USING BY VALUE LISTEN-SOCK BY VALUE 65535
               RETURNING CALL-RET
           CALL "epoll_create1" USING BY VALUE 0 RETURNING EPOLL-SOCK
           MOVE EPOLLIN TO EV1-EVENTS
           MOVE LISTEN-SOCK TO EV1-SOCK
           MOVE K-0 TO EV1-PAD
           CALL "epoll_ctl" USING BY VALUE EPOLL-SOCK BY VALUE EPOLL-CTL-ADD
               BY VALUE LISTEN-SOCK BY REFERENCE EV-ONE RETURNING CALL-RET.

      *> ================================================================
      *> the event loop
      *> ================================================================
      *> Deliver SIGTERM to the event loop for normal runtime shutdown.
       WATCH-STOP.
           CALL "sigemptyset" USING BY REFERENCE STOP-SIGNALS
               RETURNING CALL-RET
           CALL "sigaddset" USING BY REFERENCE STOP-SIGNALS BY VALUE 15
               RETURNING CALL-RET
           CALL "signalfd" USING BY VALUE -1 BY REFERENCE STOP-SIGNALS
               BY VALUE SOCK-NONBLOCK RETURNING STOP-FD
           IF STOP-FD < 0
               EXIT PARAGRAPH
           END-IF
           MOVE EPOLLIN TO EV1-EVENTS
           MOVE STOP-FD TO EV1-SOCK
           CALL "epoll_ctl" USING BY VALUE EPOLL-SOCK BY VALUE EPOLL-CTL-ADD
               BY VALUE STOP-FD BY REFERENCE EV-ONE RETURNING CALL-RET
           IF CALL-INT = 0
               CALL "sigprocmask" USING BY VALUE 0 BY REFERENCE STOP-SIGNALS
                   BY VALUE 0 RETURNING CALL-RET
           END-IF.

       EVENT-LOOP.
           PERFORM FOREVER
               CALL "syscall" USING BY VALUE SYS-EPOLL-WAIT
                   BY VALUE EPOLL-SOCK BY REFERENCE EVENTS
                   BY VALUE MAX-EVENTS BY VALUE -1
                   RETURNING CALL-RET
               MOVE CALL-INT TO NEV
               PERFORM VARYING EI FROM K-1 BY 1 UNTIL EI > NEV
                   MOVE EV-SOCK(EI) TO SOCK
                   IF SOCK = STOP-FD
                       EXIT PARAGRAPH
                   END-IF
                   IF SOCK = LISTEN-SOCK
                       PERFORM ACCEPT-CONNECTIONS
                   ELSE
                       IF EV-EVENTS(EI) >= EPOLLOUT AND EV-EVENTS(EI) < 8
                           PERFORM FLUSH-HELD
                       ELSE
                           PERFORM SERVE-CONNECTION
                       END-IF
                   END-IF
               END-PERFORM
           END-PERFORM.

       ACCEPT-CONNECTIONS.
           PERFORM VARYING AI FROM K-1 BY 1 UNTIL AI > ACCEPT-BATCH
               CALL "accept4" USING BY VALUE LISTEN-SOCK BY VALUE 0
                   BY VALUE 0 BY VALUE SOCK-NONBLOCK RETURNING CALL-RET
               MOVE CALL-INT TO NEW-SOCK
               IF NEW-SOCK < 0
                   MOVE ACCEPT-BATCH TO AI
               ELSE
                   IF NEW-SOCK > MAX-SOCK
                       CALL "close" USING BY VALUE NEW-SOCK RETURNING CALL-RET
                   ELSE
                       MOVE NEW-SOCK TO FX
                       ADD 1 TO FX
                       MOVE K-0 TO PEND-LEN(FX)
                       MOVE K-0 TO OUT-LEN(FX)
                       MOVE EDGE-READ TO EV1-EVENTS
                       MOVE NEW-SOCK TO EV1-SOCK
                       CALL "epoll_ctl" USING BY VALUE EPOLL-SOCK
                           BY VALUE EPOLL-CTL-ADD BY VALUE NEW-SOCK
                           BY REFERENCE EV-ONE RETURNING CALL-RET
                   END-IF
               END-IF
           END-PERFORM.

      *> read what the client sent, answer every whole request in it, send
      *> the answers in one go
       SERVE-CONNECTION.
           MOVE SOCK TO FX
           ADD 1 TO FX
           MOVE K-0 TO RL
           IF PEND-LEN(FX) > 0
               MOVE PEND-LEN(FX) TO RL
               MOVE PEND-BUF(FX)(1:RL) TO RB(1:RL)
           END-IF
           MOVE RB-SIZE TO REST
           SUBTRACT RL FROM REST
           CALL "syscall" USING BY VALUE SYS-RECVFROM BY VALUE SOCK
               BY REFERENCE RB(RL + 1:) BY VALUE REST BY VALUE 0
               BY VALUE 0 BY VALUE 0 RETURNING CALL-RET
           MOVE CALL-INT TO RN
           IF RN <= 0
               IF RN = 0 OR EV-EVENTS(EI) >= 8
                   PERFORM CLOSE-CONNECTION
               ELSE
                   PERFORM REARM-INPUT
               END-IF
               EXIT PARAGRAPH
           END-IF
      *>   A short stream read exhausted what was available. If it filled
      *>   the buffer, recheck readiness so a longer pipeline cannot stall.
      *>   EPOLLRDHUP may arrive together with the last bytes. Recheck
      *>   after consuming them to observe EOF even after a short read.
           IF RN = REST OR EV-EVENTS(EI) >= 8192
               PERFORM REARM-INPUT
           END-IF
           MOVE K-0 TO PEND-LEN(FX)
           ADD RN TO RL
      *>   a sentinel LF after the last byte stops every scan
           MOVE LIT-LF TO RB(RL + 1:1)
           MOVE K-0 TO WL
           MOVE K-0 TO WANT-CLOSE
           MOVE K-1 TO S
           MOVE K-0 TO INCOMPLETE
           PERFORM UNTIL S > RL OR INCOMPLETE = 1 OR WANT-CLOSE = 1
               PERFORM ANSWER-REQUEST
           END-PERFORM
           IF INCOMPLETE = 1
               MOVE RL TO REST
               SUBTRACT S FROM REST
               ADD 1 TO REST
               IF REST > PEND-SIZE
                   MOVE K-1 TO WANT-CLOSE
                   PERFORM ANSWER-431
               ELSE
                   MOVE REST TO PEND-LEN(FX)
                   MOVE RB(S:REST) TO PEND-BUF(FX)(1:REST)
               END-IF
           END-IF
           IF WL > 0
               PERFORM SEND-ANSWERS
           END-IF
           IF WANT-CLOSE = 1 AND OUT-LEN(FX) = 0
               PERFORM CLOSE-CONNECTION
           END-IF.

       REARM-INPUT.
           MOVE EDGE-READ TO EV1-EVENTS
           MOVE SOCK TO EV1-SOCK
           CALL "epoll_ctl" USING BY VALUE EPOLL-SOCK
               BY VALUE EPOLL-CTL-MOD BY VALUE SOCK BY REFERENCE EV-ONE
               RETURNING CALL-RET.

       SEND-ANSWERS.
           CALL "syscall" USING BY VALUE SYS-SENDTO BY VALUE SOCK
               BY REFERENCE WB BY VALUE WL BY VALUE MSG-NOSIGNAL
               BY VALUE 0 BY VALUE 0 RETURNING CALL-RET
           MOVE CALL-INT TO SENT
           IF SENT = WL
               EXIT PARAGRAPH
           END-IF
           IF SENT < 0
               MOVE K-0 TO SENT
           END-IF
           MOVE WL TO REST
           SUBTRACT SENT FROM REST
      *>   Only a blocked socket needs its own copy of unsent bytes.
           ALLOCATE REST CHARACTERS RETURNING OUT-PTR(FX)
           SET ADDRESS OF HELD TO OUT-PTR(FX)
           MOVE WB(SENT + 1:REST) TO HELD(1:REST)
           MOVE REST TO OUT-LEN(FX)
           MOVE WANT-CLOSE TO OUT-CLOSE(FX)
           MOVE K-0 TO OUT-OFF(FX)
           MOVE EPOLLOUT TO EV1-EVENTS
           MOVE SOCK TO EV1-SOCK
           CALL "epoll_ctl" USING BY VALUE EPOLL-SOCK BY VALUE EPOLL-CTL-MOD
               BY VALUE SOCK BY REFERENCE EV-ONE RETURNING CALL-RET.

      *> the socket can take more of a held answer
       FLUSH-HELD.
           MOVE SOCK TO FX
           ADD 1 TO FX
           MOVE OUT-LEN(FX) TO REST
           SUBTRACT OUT-OFF(FX) FROM REST
           SET ADDRESS OF HELD TO OUT-PTR(FX)
           CALL "send" USING BY VALUE SOCK
               BY REFERENCE HELD(OUT-OFF(FX) + 1:REST)
               BY VALUE REST BY VALUE MSG-NOSIGNAL RETURNING SENT
           IF SENT < 0
               PERFORM CLOSE-CONNECTION
               EXIT PARAGRAPH
           END-IF
           ADD SENT TO OUT-OFF(FX)
           IF OUT-OFF(FX) >= OUT-LEN(FX)
               IF OUT-CLOSE(FX) = 1
                   PERFORM CLOSE-CONNECTION
                   EXIT PARAGRAPH
               END-IF
               FREE OUT-PTR(FX)
               MOVE K-0 TO OUT-LEN(FX)
               PERFORM REARM-INPUT
           END-IF.

       CLOSE-CONNECTION.
           MOVE SOCK TO FX
           ADD 1 TO FX
           MOVE K-0 TO PEND-LEN(FX)
           IF OUT-LEN(FX) > 0
               FREE OUT-PTR(FX)
           END-IF
           MOVE K-0 TO OUT-LEN(FX)
           CALL "close" USING BY VALUE SOCK RETURNING CALL-RET.

      *> ================================================================
      *> one request, from RB(S:)
      *> ================================================================
       ANSWER-REQUEST.
           MOVE K-0 TO BAD
           MOVE K-0 TO HTTP10
           MOVE K-0 TO KEEP-ALIVE
           MOVE K-0 TO CONN-CLOSE
           MOVE K-0 TO HAVE-CT
           MOVE K-0 TO CT-OK
           MOVE K-0 TO ADD-COUNT
           MOVE K-M1 TO CLEN
           MOVE K-0 TO STATUS-CODE
      *>   the request line: METHOD SP TARGET SP VERSION
           MOVE S TO P
           CALL "rawmemchr" USING BY REFERENCE RB(P:) BY VALUE 10
               RETURNING FOUND-ADDRESS
           SUBTRACT OFFSET-BASE FROM FOUND-POS
           MOVE FOUND-POS TO P-OFFSET
           IF P > RL
               MOVE K-1 TO INCOMPLETE
               EXIT PARAGRAPH
           END-IF
           MOVE P TO LE
           IF LE > S AND RB(LE - 1:1) = X"0D"
               SUBTRACT 1 FROM LE
           END-IF
           IF RB(S:5) = "BREW " OR RB(S:5) = "POST "
               MOVE S TO TS
               ADD 5 TO TS
           ELSE
               MOVE K-405 TO STATUS-CODE
               MOVE S TO TS
               PERFORM UNTIL TS >= LE OR RB(TS:1) = SPACE
                   ADD 1 TO TS
               END-PERFORM
               ADD 1 TO TS
           END-IF
           MOVE TS TO TE
           PERFORM UNTIL TE >= LE OR RB(TE:1) = SPACE
               ADD 1 TO TE
           END-PERFORM
           MOVE TE TO TL
           SUBTRACT TS FROM TL
           MOVE TE TO T
           ADD 1 TO T
           MOVE LE TO NL
           SUBTRACT T FROM NL
           IF NL = 8 AND RB(T:8) = "HTTP/1.1"
               CONTINUE
           ELSE
               IF NL = 8 AND RB(T:8) = "HTTP/1.0"
                   MOVE K-1 TO HTTP10
               ELSE
                   MOVE K-1 TO BAD
               END-IF
           END-IF
      *>   the header lines, up to the empty one
           ADD 1 TO P
           PERFORM FOREVER
               IF P < RL AND RB(P:2) = X"0D0A"
                   ADD 2 TO P
                   EXIT PERFORM
               END-IF
               MOVE P TO LS
      *>       The LF sentinel guarantees a match within the read buffer.
               CALL "rawmemchr" USING BY REFERENCE RB(P:) BY VALUE 10
                   RETURNING FOUND-ADDRESS
               SUBTRACT OFFSET-BASE FROM FOUND-POS
               MOVE FOUND-POS TO P-OFFSET
               IF P > RL
                   MOVE K-1 TO INCOMPLETE
                   EXIT PARAGRAPH
               END-IF
               MOVE P TO LE
               IF LE > LS AND RB(LE - 1:1) = X"0D"
                   SUBTRACT 1 FROM LE
               END-IF
               ADD 1 TO P
               IF LE = LS
                   EXIT PERFORM
               END-IF
               PERFORM READ-HEADER
           END-PERFORM
      *>   the body: Content-Length bytes
           MOVE P TO BODY-START
           IF CLEN < 0
               MOVE K-0 TO CLEN
           END-IF
           MOVE CLEN TO REQ-END
           ADD P TO REQ-END
           MOVE REQ-END TO BQ
           SUBTRACT 1 FROM BQ
           IF BQ > RL
               MOVE K-1 TO INCOMPLETE
               EXIT PARAGRAPH
           END-IF
           MOVE REQ-END TO S
           IF CONN-CLOSE = 1 OR (HTTP10 = 1 AND KEEP-ALIVE = 0)
               MOVE K-1 TO WANT-CLOSE
           END-IF
           IF BAD = 1
               MOVE K-1 TO WANT-CLOSE
               MOVE K-400 TO STATUS-CODE
           END-IF
           IF STATUS-CODE NOT = 0
               PERFORM ANSWER-ERROR
               EXIT PARAGRAPH
           END-IF
           PERFORM BREW-ANSWER.

      *> a header line RB(LS:LE - LS): which header, and its value
       READ-HEADER.
      *>   Locate the colon directly for canonical field names. Unknown
      *>   fields and other casings use the ordinary bounded scan.
           MOVE LE TO NL
           SUBTRACT LS FROM NL
           MOVE K-1 TO FIELD-KNOWN
           EVALUATE TRUE
               WHEN NL >= 5 AND RB(LS:5) = "Host:"
                   EXIT PARAGRAPH
               WHEN NL >= 13 AND RB(LS:13) = "Content-Type:"
                   MOVE K-12 TO NL
               WHEN NL >= 15 AND RB(LS:15) = "Content-Length:"
                   MOVE K-14 TO NL
               WHEN NL >= 17 AND RB(LS:17) = "Accept-Additions:"
                   MOVE K-16 TO NL
               WHEN OTHER
                   MOVE K-0 TO FIELD-KNOWN
           END-EVALUATE
           MOVE LS TO NE
           IF FIELD-KNOWN = 1
               ADD NL TO NE
           ELSE
               PERFORM UNTIL NE >= LE OR RB(NE:1) = ":"
                   ADD 1 TO NE
               END-PERFORM
               IF NE >= LE
                   MOVE K-1 TO BAD
                   EXIT PARAGRAPH
               END-IF
               MOVE NE TO NL
               SUBTRACT LS FROM NL
           END-IF
           MOVE NE TO VS
           ADD 1 TO VS
           PERFORM UNTIL VS >= LE OR (RB(VS:1) NOT = SPACE AND RB(VS:1) NOT = X"09")
               ADD 1 TO VS
           END-PERFORM
           MOVE LE TO VE
           PERFORM UNTIL VE <= VS OR (RB(VE - 1:1) NOT = SPACE AND RB(VE - 1:1) NOT = X"09")
               SUBTRACT 1 FROM VE
           END-PERFORM
           EVALUATE NL
               WHEN 4
                   CONTINUE
               WHEN 14
                   IF FIELD-KNOWN = 1
                       PERFORM TAKE-CONTENT-LENGTH
                   ELSE
                       PERFORM LOWER-NAME
                       IF NAME-WORK(1:14) = "content-length"
                           PERFORM TAKE-CONTENT-LENGTH
                       END-IF
                   END-IF
               WHEN 16
                   IF FIELD-KNOWN = 1
                       PERFORM SAVE-ADDITIONS
                   ELSE
                       PERFORM LOWER-NAME
                       IF NAME-WORK(1:16) = "accept-additions"
                           PERFORM SAVE-ADDITIONS
                       END-IF
                   END-IF
               WHEN 12
                   IF FIELD-KNOWN = 1
                       PERFORM TAKE-CONTENT-TYPE
                   ELSE
                       PERFORM LOWER-NAME
                       IF NAME-WORK(1:12) = "content-type"
                           PERFORM TAKE-CONTENT-TYPE
                       END-IF
                   END-IF
               WHEN 10
                   PERFORM LOWER-NAME
                   IF NAME-WORK(1:10) = "connection"
                       PERFORM TAKE-CONNECTION
                   END-IF
               WHEN 17
                   PERFORM LOWER-NAME
                   IF NAME-WORK(1:17) = "transfer-encoding"
                       IF STATUS-CODE = 0
                           MOVE K-501 TO STATUS-CODE
                       END-IF
                       MOVE K-1 TO WANT-CLOSE
                   END-IF
               WHEN OTHER
                   CONTINUE
           END-EVALUATE.

       SAVE-ADDITIONS.
           ADD 1 TO ADD-COUNT
           MOVE VS TO ADD-S(ADD-COUNT)
           MOVE VE TO ADD-E(ADD-COUNT).

       LOWER-NAME.
           MOVE SPACES TO NAME-WORK
           MOVE RB(LS:NL) TO NAME-WORK(1:NL)
           INSPECT NAME-WORK CONVERTING
               "ABCDEFGHIJKLMNOPQRSTUVWXYZ" TO "abcdefghijklmnopqrstuvwxyz".

       TAKE-CONTENT-LENGTH.
           IF CLEN >= 0
               MOVE K-1 TO BAD
           END-IF
           MOVE K-0 TO CLEN
           IF VS >= VE
               MOVE K-1 TO BAD
           END-IF
           PERFORM VARYING Q FROM VS BY 1 UNTIL Q >= VE
               MOVE RB(Q:1) TO CHX
               IF CHN < 48 OR CHN > 57 OR CLEN > 1000000
                   MOVE K-1 TO BAD
                   MOVE VE TO Q
               ELSE
                   MOVE CHN TO DIGIT
                   SUBTRACT 48 FROM DIGIT
                   ADD CLEN TO CLEN
                   MOVE CLEN TO BQ
                   ADD CLEN TO CLEN
                   ADD CLEN TO CLEN
                   ADD BQ TO CLEN
                   ADD DIGIT TO CLEN
               END-IF
           END-PERFORM
           IF CLEN > 1024
               MOVE K-413 TO STATUS-CODE
               MOVE K-1 TO WANT-CLOSE
               MOVE K-0 TO CLEN
           END-IF.

       TAKE-CONTENT-TYPE.
           MOVE K-1 TO HAVE-CT
           MOVE VE TO NL
           SUBTRACT VS FROM NL
           EVALUATE NL
               WHEN 17
                   IF RB(VS:17) = "message/coffeepot"
                       MOVE K-1 TO CT-OK
                   END-IF
               WHEN 30
                   IF RB(VS:30) = "application/coffee-pot-command"
                       MOVE K-1 TO CT-OK
                   END-IF
           END-EVALUATE
           IF CT-OK = 0 AND NL <= 32 AND NL > 0
               MOVE SPACES TO NAME-WORK
               MOVE RB(VS:NL) TO NAME-WORK(1:NL)
               INSPECT NAME-WORK CONVERTING
                   "ABCDEFGHIJKLMNOPQRSTUVWXYZ" TO "abcdefghijklmnopqrstuvwxyz"
               IF NAME-WORK = "message/coffeepot"
                  OR NAME-WORK = "application/coffee-pot-command"
                   MOVE K-1 TO CT-OK
               END-IF
           END-IF.

       TAKE-CONNECTION.
           MOVE VE TO NL
           SUBTRACT VS FROM NL
           IF NL > 0 AND NL <= 32
               MOVE SPACES TO NAME-WORK
               MOVE RB(VS:NL) TO NAME-WORK(1:NL)
               INSPECT NAME-WORK CONVERTING
                   "ABCDEFGHIJKLMNOPQRSTUVWXYZ" TO "abcdefghijklmnopqrstuvwxyz"
               IF NAME-WORK = "close"
                   MOVE K-1 TO CONN-CLOSE
               END-IF
               IF NAME-WORK = "keep-alive"
                   MOVE K-1 TO KEEP-ALIVE
               END-IF
           END-IF.

      *> ================================================================
      *> the coffee
      *> ================================================================
       BREW-ANSWER.
           PERFORM FIND-POT
           IF STATUS-CODE NOT = 0
               PERFORM ANSWER-ERROR
               EXIT PARAGRAPH
           END-IF
           IF POT-ZERO = 1
               MOVE H418 TO WB(WL + 1:69)
               ADD 69 TO WL
               MOVE K-15 TO BODY-LEN
               MOVE LIT-STOUT TO BODY(1:15)
               PERFORM PUT-LENGTH-AND-BODY
               EXIT PARAGRAPH
           END-IF
           IF CT-OK = 0
               MOVE K-415 TO STATUS-CODE
               PERFORM ANSWER-ERROR
               EXIT PARAGRAPH
           END-IF
      *>   the body: start or stop
           MOVE K-0 TO IS-STOP
           EVALUATE CLEN
               WHEN 5
                   IF RB(BODY-START:5) NOT = "start"
                       MOVE K-400 TO STATUS-CODE
                   END-IF
               WHEN 4
                   IF RB(BODY-START:4) = "stop"
                       MOVE K-1 TO IS-STOP
                   ELSE
                       MOVE K-400 TO STATUS-CODE
                   END-IF
               WHEN OTHER
                   MOVE K-400 TO STATUS-CODE
           END-EVALUATE
           PERFORM READ-ADDITIONS
           IF OFF-MENU = 1
               PERFORM ANSWER-406
               EXIT PARAGRAPH
           END-IF
           IF STATUS-CODE NOT = 0
               PERFORM ANSWER-ERROR
               EXIT PARAGRAPH
           END-IF
           IF IS-STOP = 1
               MOVE LIT-STOPPED TO BODY(1:7)
               MOVE K-7 TO BODY-LEN
           ELSE
               PERFORM POUR-ADDITIONS
           END-IF
           IF UNSAFE = 1
               MOVE H200-NO TO WB(WL + 1:69)
               ADD 69 TO WL
           ELSE
               MOVE H200-SAFE TO WB(WL + 1:80)
               ADD 80 TO WL
           END-IF
           PERFORM PUT-LENGTH-AND-BODY.

      *> the target: /pot-N, or <coffee-scheme>://<host>/pot-N
       FIND-POT.
           MOVE K-0 TO POT-ZERO
           IF TL > 0 AND RB(TS:1) = "/"
               MOVE TS TO T
           ELSE
               MOVE TS TO Q
               PERFORM UNTIL Q >= TE OR RB(Q:1) = ":"
                   ADD 1 TO Q
               END-PERFORM
               MOVE Q TO BQ
               ADD 2 TO BQ
               IF BQ >= TE OR RB(Q:3) NOT = "://"
                   MOVE K-404 TO STATUS-CODE
                   EXIT PARAGRAPH
               END-IF
               MOVE Q TO NL
               SUBTRACT TS FROM NL
               PERFORM FIND-SCHEME
               IF SCHEME-OK = 0
                   MOVE K-404 TO STATUS-CODE
                   EXIT PARAGRAPH
               END-IF
               MOVE Q TO T
               ADD 3 TO T
               PERFORM UNTIL T >= TE OR RB(T:1) = "/"
                   ADD 1 TO T
               END-PERFORM
           END-IF
      *>   RB(T:) is /pot-<digits>, up to TE
           MOVE TE TO NL
           SUBTRACT T FROM NL
           IF NL < 6 OR RB(T:5) NOT = "/pot-"
               MOVE K-404 TO STATUS-CODE
               EXIT PARAGRAPH
           END-IF
           MOVE K-1 TO POT-ZERO
           ADD 5 TO T
           PERFORM VARYING Q FROM T BY 1 UNTIL Q >= TE
               MOVE RB(Q:1) TO CHX
               IF CHN < 48 OR CHN > 57
                   MOVE K-404 TO STATUS-CODE
                   MOVE K-0 TO POT-ZERO
                   EXIT PARAGRAPH
               END-IF
               IF CHN NOT = 48
                   MOVE K-0 TO POT-ZERO
               END-IF
           END-PERFORM.

      *> is RB(TS:NL) one of the RFC's 23 schemes, byte for byte?
       FIND-SCHEME.
           MOVE K-0 TO SCHEME-OK
           EVALUATE NL
               WHEN 4
                   IF RB(TS:4) = "kafe" OR
                    RB(TS:4) = "kava" OR
                    RB(TS:4) = "kafo" OR
                    RB(TS:4) = "kohv"
                       MOVE K-1 TO SCHEME-OK
                   END-IF
               WHEN 5
                   IF RB(TS:5) = "kahva" OR
                    RB(TS:5) = "kaffe" OR
                    RB(TS:5) = "kahvi"
                       MOVE K-1 TO SCHEME-OK
                   END-IF
               WHEN 6
                   IF RB(TS:6) = "koffie" OR
                    RB(TS:6) = "akeita" OR
                    RB(TS:6) = "koffee" OR
                    RB(TS:6) = "coffee"
                       MOVE K-1 TO SCHEME-OK
                   END-IF
               WHEN 8
                   IF RB(TS:8) = "%4Baffee"
                       MOVE K-1 TO SCHEME-OK
                   END-IF
               WHEN 9
                   IF RB(TS:9) = "caf%C3%E8" OR
                    RB(TS:9) = "k%C3%A1va"
                       MOVE K-1 TO SCHEME-OK
                   END-IF
               WHEN 15
                   IF RB(TS:15) = "q%C3%A6hv%C3%A6"
                       MOVE K-1 TO SCHEME-OK
                   END-IF
               WHEN 18
                   IF RB(TS:18) = "%E5%92%96%E5%95%A1" OR
                    RB(TS:18) = "%EC%BB%A4%ED%94%BC"
                       MOVE K-1 TO SCHEME-OK
                   END-IF
               WHEN 24
                   IF RB(TS:24) = "%D9%82%D9%87%D9%88%D8%A9" OR
                    RB(TS:24) = "%CE%BA%CE%B1%CF%86%CE%AD" OR
                    RB(TS:24) = "%D0%BA%D0%BE%D1%84%D0%B5"
                       MOVE K-1 TO SCHEME-OK
                   END-IF
               WHEN 36
                   IF RB(TS:36) = "%E0%A4%95%E0%A5%8C%E0%A4%AB%E0%A5%80" OR
                    RB(TS:36) = "%E3%82%B3%E3%83%BC%E3%83%92%E3%83%BC" OR
                    RB(TS:36) = "%E0%B8%81%E0%B8%B2%E0%B9%81%E0%B8%9F"
                       MOVE K-1 TO SCHEME-OK
                   END-IF
           END-EVALUATE.

      *> Accept-Additions: items split by ",", each a name and ";" parameters
       READ-ADDITIONS.
           MOVE K-0 TO NADD
           MOVE K-0 TO OFF-MENU
           MOVE K-0 TO UNSAFE
      *> Treat repeated list fields like one comma-separated list in wire order.
           PERFORM VARYING ADD-INDEX FROM K-1 BY 1
               UNTIL ADD-INDEX > ADD-COUNT OR OFF-MENU = 1
               MOVE ADD-E(ADD-INDEX) TO IS-EN
               MOVE ADD-S(ADD-INDEX) TO IS-ST
               PERFORM UNTIL IS-ST >= IS-EN OR OFF-MENU = 1
                   PERFORM READ-ITEM
                   MOVE Q TO IS-ST
                   ADD 1 TO IS-ST
               END-PERFORM
           END-PERFORM.

      *> Stop at a comma or the field end, leaving Q on the delimiter.
       READ-ITEM.
      *>   the name, up to ";" or the item's end, without spaces around it
           MOVE IS-ST TO NM-S
           PERFORM UNTIL NM-S >= IS-EN OR (RB(NM-S:1) NOT = SPACE AND RB(NM-S:1) NOT = X"09")
               ADD 1 TO NM-S
           END-PERFORM
           MOVE NM-S TO Q
           PERFORM UNTIL Q >= IS-EN OR RB(Q:1) = ";" OR RB(Q:1) = ","
               ADD 1 TO Q
           END-PERFORM
           MOVE Q TO NM-E
           PERFORM UNTIL NM-E <= NM-S OR (RB(NM-E - 1:1) NOT = SPACE AND RB(NM-E - 1:1) NOT = X"09")
               SUBTRACT 1 FROM NM-E
           END-PERFORM
           MOVE NM-E TO NM-L
           SUBTRACT NM-S FROM NM-L
           IF NM-L = 0 AND (Q >= IS-EN OR RB(Q:1) = ",")
      *>       an empty item, as in "a,,b": skipped
               EXIT PARAGRAPH
           END-IF
           PERFORM FIND-ADDITION
           IF ITEM = 0
               MOVE K-1 TO OFF-MENU
               EXIT PARAGRAPH
           END-IF
      *>   the parameters: only q counts
           MOVE K-1000000000 TO QV
           PERFORM UNTIL Q >= IS-EN OR RB(Q:1) = ","
               ADD 1 TO Q
               PERFORM READ-PARAMETER
           END-PERFORM
           IF NADD >= 64
               MOVE K-431 TO STATUS-CODE
           ELSE
               ADD 1 TO NADD
               MOVE ITEM TO ADD-ITEM(NADD)
               MOVE QV TO ADD-Q(NADD)
           END-IF
           IF ITEM > 10 AND QV > 0
               MOVE K-1 TO UNSAFE
           END-IF.

      *> a parameter from RB(Q:), up to the next ";" or the item's end
       READ-PARAMETER.
           PERFORM UNTIL Q >= IS-EN OR (RB(Q:1) NOT = SPACE AND RB(Q:1) NOT = X"09")
               ADD 1 TO Q
           END-PERFORM
           IF Q < IS-EN AND (RB(Q:1) = "q" OR RB(Q:1) = "Q")
               ADD 1 TO Q
               PERFORM UNTIL Q >= IS-EN OR (RB(Q:1) NOT = SPACE AND RB(Q:1) NOT = X"09")
                   ADD 1 TO Q
               END-PERFORM
               IF Q < IS-EN AND RB(Q:1) = "="
                   ADD 1 TO Q
                   PERFORM UNTIL Q >= IS-EN OR (RB(Q:1) NOT = SPACE AND RB(Q:1) NOT = X"09")
                       ADD 1 TO Q
                   END-PERFORM
                   PERFORM READ-WEIGHT
               END-IF
           END-IF
           PERFORM UNTIL Q >= IS-EN OR RB(Q:1) = ";" OR RB(Q:1) = ","
               ADD 1 TO Q
           END-PERFORM.

      *> a weight: digits, then optionally "." and up to nine more, in billionths
       READ-WEIGHT.
           MOVE K-0 TO QV
           PERFORM UNTIL Q >= IS-EN
               MOVE RB(Q:1) TO CHX
               IF CHN < 48 OR CHN > 57
                   EXIT PERFORM
               END-IF
               IF CHN NOT = 48
                   MOVE K-1000000000 TO QV
               END-IF
               ADD 1 TO Q
           END-PERFORM
           IF Q < IS-EN AND RB(Q:1) = "."
               ADD 1 TO Q
               MOVE K-1 TO K
               PERFORM UNTIL Q >= IS-EN
                   MOVE RB(Q:1) TO CHX
                   IF CHN < 48 OR CHN > 57
                       EXIT PERFORM
                   END-IF
                   IF K <= 9
                       MOVE CHN TO DIGIT
                       SUBTRACT 47 FROM DIGIT
                       ADD FRAC-W(K, DIGIT) TO QV
                       ADD 1 TO K
                   END-IF
                   ADD 1 TO Q
               END-PERFORM
           END-IF.

      *> which menu item is RB(NM-S:NM-L)?  0 when none
       FIND-ADDITION.
           MOVE K-0 TO ITEM
           EVALUATE NM-L
               WHEN 4
                   IF RB(NM-S:4) = "Skim"
                       MOVE K-5 TO ITEM
                   END-IF
               WHEN 3
                   IF RB(NM-S:3) = "Rum"
                       MOVE K-12 TO ITEM
                   END-IF
               WHEN 5
                   IF RB(NM-S:5) = "Cream"
                       MOVE K-1 TO ITEM
                   END-IF
               WHEN 6
                   EVALUATE TRUE
                       WHEN RB(NM-S:6) = "Almond"
                           MOVE K-8 TO ITEM
                       WHEN RB(NM-S:6) = "Whisky"
                           MOVE K-11 TO ITEM
                       WHEN RB(NM-S:6) = "Kahlua"
                           MOVE K-13 TO ITEM
                   END-EVALUATE
               WHEN 7
                   EVALUATE TRUE
                       WHEN RB(NM-S:7) = "Vanilla"
                           MOVE K-7 TO ITEM
                       WHEN RB(NM-S:7) = "Aquavit"
                           MOVE K-14 TO ITEM
                   END-EVALUATE
               WHEN 9
                   EVALUATE TRUE
                       WHEN RB(NM-S:9) = "Part-Skim"
                           MOVE K-4 TO ITEM
                       WHEN RB(NM-S:9) = "Non-Dairy"
                           MOVE K-6 TO ITEM
                       WHEN RB(NM-S:9) = "Raspberry"
                           MOVE K-9 TO ITEM
                       WHEN RB(NM-S:9) = "Chocolate"
                           MOVE K-10 TO ITEM
                   END-EVALUATE
               WHEN 10
                   IF RB(NM-S:10) = "Whole-milk"
                       MOVE K-3 TO ITEM
                   END-IF
               WHEN 13
                   IF RB(NM-S:13) = "Half-and-half"
                       MOVE K-2 TO ITEM
                   END-IF
           END-EVALUATE.

      *> the additions with q above 0, heaviest first, equal weights in the
      *> order they came (an insertion sort is stable), joined by ", "
       POUR-ADDITIONS.
           MOVE K-0 TO K
           PERFORM VARYING J FROM K-1 BY 1 UNTIL J > NADD
               IF ADD-Q(J) > 0
                   ADD 1 TO K
                   MOVE ADD-ITEM(J) TO KEY-ITEM
                   MOVE ADD-Q(J) TO KEY-Q
                   MOVE K TO BI
                   PERFORM UNTIL BI <= 1 OR ADD-Q(BI - 1) >= KEY-Q
                       MOVE ADD-ITEM(BI - 1) TO ADD-ITEM(BI)
                       MOVE ADD-Q(BI - 1) TO ADD-Q(BI)
                       SUBTRACT 1 FROM BI
                   END-PERFORM
                   MOVE KEY-ITEM TO ADD-ITEM(BI)
                   MOVE KEY-Q TO ADD-Q(BI)
               END-IF
           END-PERFORM
           IF K = 0
               MOVE LIT-BLACK TO BODY(1:5)
               MOVE K-5 TO BODY-LEN
               EXIT PARAGRAPH
           END-IF
           MOVE K-0 TO BODY-LEN
           PERFORM VARYING J FROM K-1 BY 1 UNTIL J > K
               IF J > 1
                   MOVE LIT-COMMA TO BODY(BODY-LEN + 1:2)
                   ADD 2 TO BODY-LEN
               END-IF
               MOVE ADD-ITEM(J) TO ITEM
               MOVE MENU-LEN(ITEM) TO NL
               MOVE MENU-NAME(ITEM)(1:NL) TO BODY(BODY-LEN + 1:NL)
               ADD NL TO BODY-LEN
           END-PERFORM.

      *> "<length>\r\n[Connection: close\r\n]\r\n<body>" after a head that
      *> ends with "Content-Length: "
       PUT-LENGTH-AND-BODY.
      *>   the body's length in decimal (a body is under 1,000 bytes):
      *>   hundreds and tens by subtraction, each digit as its byte
           MOVE BODY-LEN TO LEN-REST
           MOVE K-0 TO LEN-HUND
           PERFORM UNTIL LEN-REST < 100
               SUBTRACT 100 FROM LEN-REST
               ADD 1 TO LEN-HUND
           END-PERFORM
           MOVE K-0 TO LEN-TENS
           PERFORM UNTIL LEN-REST < 10
               SUBTRACT 10 FROM LEN-REST
               ADD 1 TO LEN-TENS
           END-PERFORM
           IF LEN-HUND > 0
               MOVE LEN-HUND TO DIGN
               ADD 48 TO DIGN
               MOVE DIGX TO WB(WL + 1:1)
               ADD 1 TO WL
           END-IF
           IF LEN-HUND > 0 OR LEN-TENS > 0
               MOVE LEN-TENS TO DIGN
               ADD 48 TO DIGN
               MOVE DIGX TO WB(WL + 1:1)
               ADD 1 TO WL
           END-IF
           MOVE LEN-REST TO DIGN
           ADD 48 TO DIGN
           MOVE DIGX TO WB(WL + 1:1)
           ADD 1 TO WL
           MOVE CRLF TO WB(WL + 1:2)
           ADD 2 TO WL
           IF WANT-CLOSE = 1
               MOVE H-CLOSE TO WB(WL + 1:19)
               ADD 19 TO WL
           END-IF
           MOVE CRLF TO WB(WL + 1:2)
           ADD 2 TO WL
           MOVE BODY(1:BODY-LEN) TO WB(WL + 1:BODY-LEN)
           ADD BODY-LEN TO WL.

       ANSWER-406.
           MOVE H406 TO WB(WL + 1:71)
           ADD 71 TO WL
      *>   Join the menu in RFC order on every refusal.
           MOVE K-0 TO BODY-LEN
           PERFORM VARYING J FROM K-1 BY 1 UNTIL J > 14
               IF J > 1
                   MOVE LIT-COMMA TO BODY(BODY-LEN + 1:2)
                   ADD 2 TO BODY-LEN
               END-IF
               MOVE MENU-LEN(J) TO NL
               MOVE MENU-NAME(J)(1:NL) TO BODY(BODY-LEN + 1:NL)
               ADD NL TO BODY-LEN
           END-PERFORM
           PERFORM PUT-LENGTH-AND-BODY.

       ANSWER-431.
           MOVE K-431 TO STATUS-CODE
           PERFORM ANSWER-ERROR.

       ANSWER-ERROR.
           EVALUATE STATUS-CODE
               WHEN 400
                   MOVE "400 Bad Request" TO ERR-TEXT
                   MOVE K-15 TO ERR-LEN
               WHEN 404
                   MOVE "404 Not Found" TO ERR-TEXT
                   MOVE K-13 TO ERR-LEN
               WHEN 405
                   MOVE "405 Method Not Allowed" TO ERR-TEXT
                   MOVE K-22 TO ERR-LEN
               WHEN 413
                   MOVE "413 Content Too Large" TO ERR-TEXT
                   MOVE K-21 TO ERR-LEN
               WHEN 415
                   MOVE "415 Unsupported Media Type" TO ERR-TEXT
                   MOVE K-26 TO ERR-LEN
               WHEN 431
                   MOVE "431 Request Header Fields Too Large" TO ERR-TEXT
                   MOVE K-35 TO ERR-LEN
               WHEN OTHER
                   MOVE "501 Not Implemented" TO ERR-TEXT
                   MOVE K-19 TO ERR-LEN
           END-EVALUATE
           MOVE H-ERR-1 TO WB(WL + 1:9)
           ADD 9 TO WL
           MOVE ERR-TEXT(1:ERR-LEN) TO WB(WL + 1:ERR-LEN)
           ADD ERR-LEN TO WL
           MOVE H-ERR-2 TO WB(WL + 1:44)
           ADD 44 TO WL
           MOVE ERR-LEN TO BODY-LEN
           SUBTRACT 4 FROM BODY-LEN
           MOVE ERR-TEXT(5:BODY-LEN) TO BODY(1:BODY-LEN)
           PERFORM PUT-LENGTH-AND-BODY.
