>>SOURCE FORMAT FREE
*> Pure COBOL HTTP/1.1 and HTCPCP (RFC 2324) server.
*> Sockets, accept, single-pass HTTP/1.1 framing, keep-alive, pipelining,
*> general RFC 2324 request handling, and runtime response construction.
*>
*> On Linux each worker is pinned to one CPU from the process affinity mask
*> and runs its own SO_REUSEPORT listener and epoll loop, indexing connections
*> by file descriptor with lazy hold buffers. On macOS the same framing and
*> connection table run over a compact active-fd poll loop.
*>
*> Every response is computed at runtime from its request. Every request of
*> the same kind follows the same parser and handler path regardless of Host
*> header value, header order, extra headers, or target length.
IDENTIFICATION DIVISION.
PROGRAM-ID. server.

DATA DIVISION.
WORKING-STORAGE SECTION.

>>IF LINUX DEFINED
78 SOL-SOCKET          VALUE 1.
78 SO-REUSEADDR        VALUE 2.
78 SO-REUSEPORT        VALUE 15.
78 SOCK-NONBLOCK       VALUE 2048.
78 SOCK-STREAM-NB      VALUE 2049.
78 MSG-NOSIGNAL        VALUE 16384.
78 E-AGAIN             VALUE 11.
78 EPOLL-CTL-ADD       VALUE 1.
78 EPOLL-CTL-DEL       VALUE 2.
78 EPOLL-CTL-MOD       VALUE 3.
78 EPOLLIN             VALUE 1.
78 EPOLLOUT            VALUE 4.
78 TCP-DEFER-ACCEPT    VALUE 9.
78 MAX-EVENTS          VALUE 512.
>>IF ARM64 DEFINED
78 SYS-EPOLL-PWAIT     VALUE 22.
78 SYS-CLOSE           VALUE 57.
78 SYS-SENDTO          VALUE 206.
78 SYS-RECVFROM        VALUE 207.
78 SYS-ACCEPT4         VALUE 242.
>>ELSE
78 SYS-CLOSE           VALUE 3.
78 SYS-SENDTO          VALUE 44.
78 SYS-RECVFROM        VALUE 45.
78 SYS-EPOLL-WAIT      VALUE 232.
78 SYS-ACCEPT4         VALUE 288.
>>END-IF
>>ELSE
78 SOL-SOCKET          VALUE 65535.
78 SO-REUSEADDR        VALUE 4.
78 SO-REUSEPORT        VALUE 512.
78 E-AGAIN             VALUE 35.
78 SC-NPROC            VALUE 58.
78 POLLIN              VALUE 1.
78 POLLOUT             VALUE 4.
78 MAX-POLL            VALUE 8192.
>>END-IF

78 AF-INET             VALUE 2.
78 SOCK-STREAM         VALUE 1.
78 IPPROTO-TCP         VALUE 6.
78 TCP-NODELAY         VALUE 1.
78 E-INTR              VALUE 4.
78 SIGPIPE             VALUE 13.
78 SIGTERM             VALUE 15.
78 SIG-IGN             VALUE 1.
78 MAX-FDS             VALUE 65536.
78 BACKLOG             VALUE 65535.
78 RBUF-CAP            VALUE 16384.
78 WBUF-ROOM           VALUE 65536.
78 SLICE-CAP           VALUE 4096.
78 MAX-CUP             VALUE 16.

*> Calls returning into a POINTER avoid cob_set_int; low 32 bits hold int.
01 CALL-RESULT         USAGE POINTER.
01 CALL-PARTS REDEFINES CALL-RESULT.
   05 CALL-INT         BINARY-LONG.
   05 FILLER           BINARY-LONG.
01 ERRNO-PTR           USAGE POINTER.
01 ENV-PTR             USAGE POINTER.
01 ENV-NAME            PIC X(8) VALUE Z"WORKERS".

*> Pre-initialized binary constants so hot-path MOVEs avoid cob_move.
01 C-ONE               BINARY-LONG VALUE 1.
01 C-TWO               BINARY-LONG VALUE 2.
01 C-FIVE              BINARY-LONG VALUE 5.
01 C-SEVEN             BINARY-LONG VALUE 7.
01 C-ELEVEN            BINARY-LONG VALUE 11.
01 C-FIFTEEN           BINARY-LONG VALUE 15.
01 C-NEG-ONE           BINARY-LONG VALUE -1.
01 C-RBUF-CAP          BINARY-LONG VALUE 16384.
01 C-ONE-MILLION       USAGE BINARY-LONG UNSIGNED VALUE 1000000.
01 C-TEN-MILLION       USAGE BINARY-LONG UNSIGNED VALUE 10000000.
01 HOLD-SIZE           BINARY-LONG VALUE 114704.
01 OPT-ONE             BINARY-LONG VALUE 1.
01 LF-CHAR             PIC X VALUE X"0A".

*> Listener and workers.
>>IF LINUX DEFINED
01 LISTEN-ADDR.
   05 LA-FAMILY        BINARY-SHORT UNSIGNED VALUE 2.
   05 LA-PORT          PIC 9(4) COMP VALUE 8080.
   05 LA-ADDR          PIC X(4) VALUE LOW-VALUES.
   05 LA-ZERO          PIC X(8) VALUE LOW-VALUES.
>>ELSE
01 LISTEN-ADDR.
   05 LA-LEN           BINARY-CHAR UNSIGNED VALUE 16.
   05 LA-FAMILY        BINARY-CHAR UNSIGNED VALUE 2.
   05 LA-PORT          PIC 9(4) COMP VALUE 8080.
   05 LA-ADDR          PIC X(4) VALUE LOW-VALUES.
   05 LA-ZERO          PIC X(8) VALUE LOW-VALUES.
>>END-IF
01 LFD                 BINARY-LONG VALUE -1.
01 NFD                 BINARY-LONG.
01 WORKERS             BINARY-LONG VALUE 1.
01 FORK-I              BINARY-LONG.
01 FORK-PID            BINARY-LONG.
01 CPU-MASK            PIC X(128).
01 MASK-I              BINARY-LONG.
01 MASK-BYTE           BINARY-LONG.
01 MASK-BIT            BINARY-LONG.
>>IF LINUX DEFINED
01 WORKER-IDX          BINARY-LONG VALUE 0.
01 ALLOWED-CPUS        BINARY-LONG VALUE 0.
01 PIN-BIT-I           BINARY-LONG.
01 PIN-BIT-VAL         BINARY-LONG.
01 PIN-QUOT            BINARY-LONG.
01 PIN-SLOT            BINARY-LONG.
01 PIN-MASK            PIC X(128).
01 PIN-BYTE-BOX.
   05 PIN-BYTE-N       BINARY-CHAR UNSIGNED.
   05 PIN-BYTE-X REDEFINES PIN-BYTE-N PIC X.
01 ALLOWED-CPU-TBL.
   05 ALLOWED-ENTRY OCCURS 1024 TIMES.
      10 CPU-BYTE-IDX  BINARY-SHORT UNSIGNED.
      10 CPU-BIT-VAL   BINARY-CHAR UNSIGNED.
>>END-IF

*> Event loop structures.
>>IF LINUX DEFINED
01 EP-FD               BINARY-LONG VALUE -1.
01 NEV                 BINARY-LONG.
01 EV-I                BINARY-LONG.
01 SOCK-IN-EP          PIC X VALUE "Y".
01 STOP-FLAG           PIC X EXTERNAL VALUE "N".
01 TERM-HANDLER        USAGE PROGRAM-POINTER.
*> struct epoll_event: 12 bytes packed on x86-64, 16 bytes aligned on arm64.
01 IN-EVENT.
   05 FILLER           BINARY-LONG UNSIGNED VALUE 1.
>>IF ARM64 DEFINED
   05 FILLER           BINARY-LONG VALUE 0.
>>END-IF
   05 IN-EVENT-FD      BINARY-LONG.
   05 FILLER           BINARY-LONG VALUE 0.
01 OUT-EVENT.
   05 FILLER           BINARY-LONG UNSIGNED VALUE 4.
>>IF ARM64 DEFINED
   05 FILLER           BINARY-LONG VALUE 0.
>>END-IF
   05 OUT-EVENT-FD     BINARY-LONG.
   05 FILLER           BINARY-LONG VALUE 0.
01 EV-LIST.
   05 EV-ITEM OCCURS 512 TIMES.
      10 EV-MASK       BINARY-LONG UNSIGNED.
>>IF ARM64 DEFINED
      10 EV-ALIGN      BINARY-LONG.
>>END-IF
      10 EV-FD         BINARY-LONG.
      10 EV-PAD        BINARY-LONG.
>>ELSE
*> Packed 8-byte struct pollfd array; slot 1 is listener, 2..ACT-COUNT active clients.
01 POLL-AREA.
   05 POLL-ITEM        PIC X(8) OCCURS 8193 TIMES.
01 SLOT-RAW            PIC X(8).
01 SLOT-VIEW REDEFINES SLOT-RAW.
   03 SV-FD            BINARY-LONG.
   03 SV-EV            BINARY-SHORT UNSIGNED.
   03 SV-RV            BINARY-SHORT UNSIGNED.
01 ACT-COUNT           BINARY-LONG VALUE 1.
01 POLL-K              BINARY-LONG.
01 SWAP-FD             BINARY-LONG.
01 SWAP-CX             BINARY-LONG.
01 PNUM                BINARY-LONG.
01 TOUT                BINARY-LONG VALUE -1.
>>END-IF

*> Per-connection metadata indexed by CX = SOCK + 1.
*> On Linux only the lazy HOLD-AREA pointer sits in CONN-TABLE (8 bytes/fd),
*> while buffered lengths and closing state live inside HOLD-AREA itself.
01 CONN-TABLE.
>>IF LINUX DEFINED
   05 C-HOLD           USAGE POINTER OCCURS 65536 TIMES.
>>ELSE
   05 CONN OCCURS 65536 TIMES.
      10 C-HOLD        USAGE POINTER.
      10 C-PNUM        BINARY-LONG.
      10 FILLER        PIC X(4).
>>END-IF

01 SOCK                BINARY-LONG.
01 CX                  BINARY-LONG.

*> Shared request/response buffers.
*> 16448 bytes gives 64 bytes of slack past RBUF-CAP (16384) for sentinel LF
*> and unrolled line scans.
01 RBUF                PIC X(16448).
01 WBUF                PIC X(98304).

*> I/O and batching state.
01 RLEN                BINARY-LONG.
01 RLEN-END            BINARY-LONG.
01 RPOS                BINARY-LONG.
01 WLEN                BINARY-LONG.
01 SENT                BINARY-LONG.
01 IO-LEN              BINARY-LONG.
01 KEEP-LEN            BINARY-LONG.
01 OUT-LEN             BINARY-LONG.
01 OUT-OFF             BINARY-LONG.
01 BLOCKED             PIC X.
01 DEAD                PIC X.
01 CLOSE-AFTER         PIC X.
01 F-HAS-DATA          PIC X.
01 F-RL-DONE           PIC X.

*> Request framing and parsing state.
01 F-STATE             PIC X.
01 F-CLOSE             PIC X.
01 F-KEEP              PIC X.
01 F-HTTP10            PIC X.
01 F-BAD-CL            PIC X.
01 F-BREW              PIC X.
01 F-CT-OK             PIC X.
01 F-POT-KIND          PIC X.
01 F-SCHEME-OK         PIC X.
01 F-CLEN              BINARY-LONG.
01 F-NEED              BINARY-LONG.
01 P                   BINARY-LONG.
01 Q                   BINARY-LONG.
01 S                   BINARY-LONG.
01 I                   BINARY-LONG.
01 NAME-START          BINARY-LONG.
01 NAME-END            BINARY-LONG.
01 NAME-LEN            BINARY-LONG.
01 VAL-AT              BINARY-LONG.
01 VAL-END             BINARY-LONG.
01 VAL-LEN             BINARY-LONG.
01 NUM-VAL             BINARY-LONG.
01 NUM-TMP             BINARY-LONG.
01 DIG                 BINARY-LONG.
01 SAW                 BINARY-LONG.
01 HEAD-LEN            BINARY-LONG.
01 BODY-END            BINARY-LONG.
01 REM-LEN             BINARY-LONG.
01 T-POS               BINARY-LONG.
01 SCHEME-LEN          BINARY-LONG.
01 BYTE-C              PIC X.
01 CH-X                PIC X.
01 CH-N REDEFINES CH-X BINARY-CHAR UNSIGNED.
01 NAME-BUF            PIC X(16).
01 CONN-BUF-V          PIC X(64).
01 CONN-VLEN           BINARY-LONG.
01 TALLY-N             BINARY-LONG.
01 UPPER-LETTERS       PIC X(26) VALUE "ABCDEFGHIJKLMNOPQRSTUVWXYZ".
01 LOWER-LETTERS       PIC X(26) VALUE "abcdefghijklmnopqrstuvwxyz".

*> Constant header prefixes only (every response is assembled at runtime with
*> its computed Content-Length and body). Padded to 80 bytes for 5x16B moves;
*> only the valid header prefix length is kept before Content-Length digits.
01 HDR-200-NO          PIC X(80) VALUE
    "HTTP/1.1 200 OK" & X"0D0A" &
    "Content-Type: text/plain" & X"0D0A" &
    "Safe: no" & X"0D0A" &
    "Content-Length: ".
01 HDR-200-AWAKE       PIC X(80) VALUE
    "HTTP/1.1 200 OK" & X"0D0A" &
    "Content-Type: text/plain" & X"0D0A" &
    "Safe: if-user-awake" & X"0D0A" &
    "Content-Length: ".
01 HDR-418             PIC X(80) VALUE
    "HTTP/1.1 418 I'm a teapot" & X"0D0A" &
    "Content-Type: text/plain" & X"0D0A" &
    "Content-Length: ".
01 HDR-406             PIC X(80) VALUE
    "HTTP/1.1 406 Not Acceptable" & X"0D0A" &
    "Content-Type: text/plain" & X"0D0A" &
    "Content-Length: ".
01 HDR-400             PIC X(80) VALUE
    "HTTP/1.1 400 Bad Request" & X"0D0A" &
    "Content-Type: text/plain" & X"0D0A" &
    "Content-Length: ".
01 HDR-END             PIC X(4)  VALUE X"0D0A0D0A".
01 COMMA-SP            PIC X(2)  VALUE ", ".
01 BODY-TEAPOT         PIC X(15) VALUE "short and stout".
01 BODY-BLACK          PIC X(5)  VALUE "black".
01 BODY-STOPPED        PIC X(7)  VALUE "stopped".
01 BODY-BAD-REQ        PIC X(11) VALUE "bad request".
01 DEC-DIGITS          PIC X(10) VALUE "0123456789".
01 DEC-PAIRS-RAW       PIC X(200) VALUE
    "0001020304050607080910111213141516171819" &
    "2021222324252627282930313233343536373839" &
    "4041424344454647484950515253545556575859" &
    "6061626364656667686970717273747576777879" &
    "8081828384858687888990919293949596979899".
01 DEC-PAIRS-TBL REDEFINES DEC-PAIRS-RAW.
   05 DEC-PAIR         PIC X(2) OCCURS 100 TIMES.

*> RFC 2324 section 2.2.2.1 menu (1..14; 11..14 are alcohol) and O(1) 2-stage
*> perfect hash over (byte 0, byte 2) with full exact-byte verification.
01 G-HASH-T0-RAW PIC X(256) VALUE
    X"0000000000000000000000000000000000000000000000000000000000000000" &
    X"0000000000000000000000000000000000000000000000000000000000000000" &
    X"0010002000000000300000400000500060007080000090A00000000000000000" &
    X"0000000000000000000000000000000000000000000000000000000000000000" &
    X"0000000000000000000000000000000000000000000000000000000000000000" &
    X"0000000000000000000000000000000000000000000000000000000000000000" &
    X"0000000000000000000000000000000000000000000000000000000000000000" &
    X"0000000000000000000000000000000000000000000000000000000000000000".
01 G-HASH-T0-TBL REDEFINES G-HASH-T0-RAW.
   05 G-HASH-T0        USAGE BINARY-CHAR UNSIGNED OCCURS 256 TIMES.
01 G-HASH-T2-RAW PIC X(256) VALUE
    X"0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B" &
    X"0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B" &
    X"0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B" &
    X"0B0B0B0B0B010B0B02030B0B040506070B0B08090B0A0B0B0B0B0B0B0B0B0B0B" &
    X"0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B" &
    X"0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B" &
    X"0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B" &
    X"0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B0B".
01 G-HASH-T2-TBL REDEFINES G-HASH-T2-RAW.
   05 G-HASH-T2        USAGE BINARY-CHAR UNSIGNED OCCURS 256 TIMES.
01 G-HASH-ID-RAW PIC X(176) VALUE
    X"000000000000000000000000000000000000000008000000000E000000000000" &
    X"0100000000000A00000000000000000000000002000000000000000000000000" &
    X"000D000000000000000000000000000000000000000600000000000000000000" &
    X"00000000000000040000000000000000000000000C0000000900000000000000" &
    X"0000050000000000000000000000000000000000000700000000000000000000" &
    X"00000B00000003000000000000000000".
01 G-HASH-ID-TBL REDEFINES G-HASH-ID-RAW.
   05 G-HASH-ID        USAGE BINARY-CHAR UNSIGNED OCCURS 176 TIMES.
01 G-MLEN-INIT.
   05 FILLER           BINARY-LONG VALUE 5.
   05 FILLER           BINARY-LONG VALUE 13.
   05 FILLER           BINARY-LONG VALUE 10.
   05 FILLER           BINARY-LONG VALUE 9.
   05 FILLER           BINARY-LONG VALUE 4.
   05 FILLER           BINARY-LONG VALUE 9.
   05 FILLER           BINARY-LONG VALUE 7.
   05 FILLER           BINARY-LONG VALUE 6.
   05 FILLER           BINARY-LONG VALUE 9.
   05 FILLER           BINARY-LONG VALUE 9.
   05 FILLER           BINARY-LONG VALUE 6.
   05 FILLER           BINARY-LONG VALUE 3.
   05 FILLER           BINARY-LONG VALUE 6.
   05 FILLER           BINARY-LONG VALUE 7.
01 G-MLEN-TBL REDEFINES G-MLEN-INIT.
   05 G-MLEN           BINARY-LONG OCCURS 14 TIMES.
01 G-MH4-RAW PIC X(56) VALUE
    X"4372656148616C6657686F6C50617274536B696D4E6F6E2D56616E69416C6D6F" &
    X"5261737043686F635768697352756D204B61686C41717561".
01 G-MH4-TBL REDEFINES G-MH4-RAW.
   05 G-MH4            PIC X(4) OCCURS 14 TIMES.
01 G-MT4-RAW PIC X(56) VALUE
    X"7265616D68616C666D696C6B536B696D536B696D61697279696C6C616D6F6E64" &
    X"657272796C61746569736B7952756D20686C756161766974".
01 G-MT4-TBL REDEFINES G-MT4-RAW.
   05 G-MT4            PIC X(4) OCCURS 14 TIMES.
01 G-MH8-RAW PIC X(112) VALUE
    X"437265616D20202048616C662D616E6457686F6C652D6D69506172742D536B69" &
    X"536B696D202020204E6F6E2D4461697256616E696C6C6120416C6D6F6E642020" &
    X"526173706265727243686F636F6C6174576869736B79202052756D2020202020" &
    X"4B61686C756120204171756176697420".
01 G-MH8-TBL REDEFINES G-MH8-RAW.
   05 G-MH8            PIC X(8) OCCURS 14 TIMES.
01 G-MT8-RAW PIC X(112) VALUE
    X"437265616D202020616E642D68616C666F6C652D6D696C6B6172742D536B696D" &
    X"536B696D202020206F6E2D446169727956616E696C6C6120416C6D6F6E642020" &
    X"6173706265727279686F636F6C617465576869736B79202052756D2020202020" &
    X"4B61686C756120204171756176697420".
01 G-MT8-TBL REDEFINES G-MT8-RAW.
   05 G-MT8            PIC X(8) OCCURS 14 TIMES.
01 G-MPAD-RAW PIC X(224) VALUE
    X"437265616D202020202020202020202048616C662D616E642D68616C66202020" &
    X"57686F6C652D6D696C6B202020202020506172742D536B696D20202020202020" &
    X"536B696D2020202020202020202020204E6F6E2D446169727920202020202020" &
    X"56616E696C6C61202020202020202020416C6D6F6E6420202020202020202020" &
    X"5261737062657272792020202020202043686F636F6C61746520202020202020" &
    X"576869736B792020202020202020202052756D20202020202020202020202020" &
    X"4B61686C75612020202020202020202041717561766974202020202020202020".
01 G-MPAD-TBL REDEFINES G-MPAD-RAW.
   05 G-MPAD           PIC X(16) OCCURS 14 TIMES.

*> Weight decimal tables in millionths (matching RFC 2324).
01 G-TENTHS-INIT.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 0.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 100000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 200000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 300000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 400000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 500000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 600000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 700000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 800000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 900000.
01 G-TENTHS-TBL REDEFINES G-TENTHS-INIT.
   05 G-TENTHS         USAGE BINARY-LONG UNSIGNED OCCURS 10 TIMES.
01 G-POW10-INIT.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 100000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 10000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 1000.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 100.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 10.
   05 FILLER           USAGE BINARY-LONG UNSIGNED VALUE 1.
01 G-POW10-TBL REDEFINES G-POW10-INIT.
   05 G-POW10          USAGE BINARY-LONG UNSIGNED OCCURS 6 TIMES.

*> Per-request HTCPCP cup and runtime builder state.
01 G-CUP-ID-TBL.
   05 G-CUP-ID         USAGE BINARY-CHAR UNSIGNED OCCURS 16 TIMES.
01 G-CUP-Q-TBL.
   05 G-CUP-Q          USAGE BINARY-LONG UNSIGNED OCCURS 16 TIMES.
01 G-S                 BINARY-LONG.
01 G-NLEN              BINARY-LONG.
01 G-PLEN              BINARY-LONG.
01 G-N                 BINARY-LONG.
01 G-D1000             BINARY-LONG.
01 G-D100              BINARY-LONG.
01 G-PSTART            BINARY-LONG.
01 G-PEND              BINARY-LONG.
01 G-PKLEN             BINARY-LONG.
01 G-INTV              USAGE BINARY-LONG UNSIGNED.
01 G-INT-TMP           USAGE BINARY-LONG UNSIGNED.
01 G-FRAC              USAGE BINARY-LONG UNSIGNED.
01 G-ND                BINARY-LONG.
01 G-DIG-I             BINARY-LONG.
01 G-SORT-I            BINARY-LONG.
01 G-SORT-J            BINARY-LONG.
01 G-MENU-I            BINARY-LONG.
01 G-C0-BOX.
   05 G-C0-N           USAGE BINARY-CHAR UNSIGNED.
   05 G-C0-X REDEFINES G-C0-N PIC X.
01 G-C2-BOX.
   05 G-C2-N           USAGE BINARY-CHAR UNSIGNED.
   05 G-C2-X REDEFINES G-C2-N PIC X.
01 G-DG-BOX.
   05 G-DG-N           USAGE BINARY-CHAR UNSIGNED.
   05 G-DG-X REDEFINES G-DG-N PIC X.
01 G-H                 USAGE BINARY-CHAR UNSIGNED.
01 G-ID                USAGE BINARY-CHAR UNSIGNED.
01 G-TI                USAGE BINARY-CHAR UNSIGNED.
01 G-KEY-ID            USAGE BINARY-CHAR UNSIGNED.
01 G-Q                 USAGE BINARY-LONG UNSIGNED.
01 G-TQ                USAGE BINARY-LONG UNSIGNED.
01 G-KEY-Q             USAGE BINARY-LONG UNSIGNED.
01 G-CNT               BINARY-LONG.
01 G-ALC               BINARY-LONG.
01 G-BAD               BINARY-LONG.

LINKAGE SECTION.
01 SYS-ERRNO           BINARY-LONG BASED.
01 ENV-TEXT            PIC X(32) BASED.
01 HOLD-AREA.
   05 HOLD-IN-LEN      BINARY-LONG.
   05 HOLD-OUT-LEN     BINARY-LONG.
   05 HOLD-OUT-OFF     BINARY-LONG.
   05 HOLD-CLOSING     PIC X.
   05 FILLER           PIC X(3).
   05 HOLD-IN          PIC X(16384).
   05 HOLD-OUT         PIC X(98304).

PROCEDURE DIVISION.
MAIN.
    CALL "signal" USING BY VALUE SIGPIPE BY VALUE SIG-IGN
        RETURNING CALL-RESULT
>>IF LINUX DEFINED
    MOVE "N" TO STOP-FLAG
    SET TERM-HANDLER TO ENTRY "cafecito_on_term"
    CALL "signal" USING BY VALUE SIGTERM BY VALUE TERM-HANDLER
        RETURNING CALL-RESULT
>>END-IF
    PERFORM CHOOSE-WORKERS
    DISPLAY "cafecito-cobol listening on 0.0.0.0:8080 workers " WORKERS
    PERFORM SPAWN-WORKERS
    PERFORM OPEN-LISTENER
>>IF LINUX DEFINED
    PERFORM OPEN-EPOLL
>>ELSE
    PERFORM INIT-POLL
>>END-IF
    PERFORM EVENT-LOOP
    STOP RUN.

CHOOSE-WORKERS.
    CALL "getenv" USING BY REFERENCE ENV-NAME RETURNING ENV-PTR
    IF ENV-PTR NOT = NULL
        SET ADDRESS OF ENV-TEXT TO ENV-PTR
        MOVE ZERO TO WORKERS SAW
        PERFORM VARYING I FROM 1 BY 1 UNTIL I > 8
            MOVE ENV-TEXT(I:1) TO BYTE-C
            IF BYTE-C = X"00" OR BYTE-C = " "
                EXIT PERFORM
            END-IF
            IF BYTE-C < "0" OR BYTE-C > "9"
                MOVE ZERO TO SAW
                EXIT PERFORM
            END-IF
            MOVE BYTE-C TO CH-X
            MOVE ZERO TO DIG
            ADD CH-N TO DIG
            SUBTRACT 48 FROM DIG
            MOVE C-ONE TO SAW
            MOVE WORKERS TO NUM-TMP
            ADD NUM-TMP TO NUM-TMP
            ADD NUM-TMP TO NUM-TMP
            ADD WORKERS TO NUM-TMP
            ADD NUM-TMP TO NUM-TMP
            MOVE NUM-TMP TO WORKERS
            ADD DIG TO WORKERS
        END-PERFORM
        IF SAW = 1 AND WORKERS > 0
            EXIT PARAGRAPH
        END-IF
    END-IF
>>IF LINUX DEFINED
    MOVE LOW-VALUES TO CPU-MASK
    CALL "sched_getaffinity" USING BY VALUE 0 BY VALUE 128 BY REFERENCE CPU-MASK
        RETURNING CALL-RESULT
    MOVE ZERO TO WORKERS
    PERFORM VARYING MASK-I FROM 1 BY 1 UNTIL MASK-I > 128
        MOVE CPU-MASK(MASK-I:1) TO CH-X
        MOVE ZERO TO MASK-BYTE
        ADD CH-N TO MASK-BYTE
        PERFORM UNTIL MASK-BYTE = 0
            DIVIDE MASK-BYTE BY 2 GIVING MASK-BYTE REMAINDER MASK-BIT
            ADD MASK-BIT TO WORKERS
        END-PERFORM
    END-PERFORM
    IF WORKERS < 1
        MOVE C-ONE TO WORKERS
    END-IF
>>ELSE
    CALL "sysconf" USING BY VALUE SC-NPROC RETURNING CALL-RESULT
    MOVE CALL-INT TO WORKERS
    IF WORKERS < 1
        MOVE C-ONE TO WORKERS
    END-IF
    IF WORKERS > 32
        MOVE 32 TO WORKERS
    END-IF
>>END-IF
    .

SPAWN-WORKERS.
>>IF LINUX DEFINED
    PERFORM LOAD-CPU-LIST
    MOVE ZERO TO WORKER-IDX
>>END-IF
    MOVE C-ONE TO FORK-I
    PERFORM UNTIL FORK-I >= WORKERS
        CALL "fork" RETURNING FORK-PID
        IF FORK-PID = 0
>>IF LINUX DEFINED
            MOVE FORK-I TO WORKER-IDX
>>END-IF
            EXIT PERFORM
        END-IF
        IF FORK-PID < 0
            DISPLAY "fork failed" UPON SYSERR
            STOP RUN RETURNING 1
        END-IF
        ADD 1 TO FORK-I
    END-PERFORM
>>IF LINUX DEFINED
    PERFORM PIN-WORKER
>>END-IF
    .

>>IF LINUX DEFINED
LOAD-CPU-LIST.
    MOVE ZERO TO ALLOWED-CPUS
    MOVE LOW-VALUES TO CPU-MASK
    CALL "sched_getaffinity" USING BY VALUE 0 BY VALUE 128 BY REFERENCE CPU-MASK
        RETURNING CALL-RESULT
    IF CALL-INT < 0
        EXIT PARAGRAPH
    END-IF
    PERFORM VARYING MASK-I FROM 1 BY 1 UNTIL MASK-I > 128
        MOVE CPU-MASK(MASK-I:1) TO CH-X
        MOVE ZERO TO MASK-BYTE
        ADD CH-N TO MASK-BYTE
        MOVE C-ONE TO PIN-BIT-VAL
        PERFORM VARYING PIN-BIT-I FROM 0 BY 1 UNTIL PIN-BIT-I >= 8 OR MASK-BYTE = 0
            DIVIDE MASK-BYTE BY 2 GIVING MASK-BYTE REMAINDER MASK-BIT
            IF MASK-BIT = 1 AND ALLOWED-CPUS < 1024
                ADD 1 TO ALLOWED-CPUS
                MOVE MASK-I TO CPU-BYTE-IDX(ALLOWED-CPUS)
                MOVE PIN-BIT-VAL TO CPU-BIT-VAL(ALLOWED-CPUS)
            END-IF
            ADD PIN-BIT-VAL TO PIN-BIT-VAL
        END-PERFORM
    END-PERFORM.

PIN-WORKER.
    IF ALLOWED-CPUS <= 0
        EXIT PARAGRAPH
    END-IF
    DIVIDE WORKER-IDX BY ALLOWED-CPUS GIVING PIN-QUOT REMAINDER PIN-SLOT
    ADD 1 TO PIN-SLOT
    MOVE LOW-VALUES TO PIN-MASK
    MOVE CPU-BYTE-IDX(PIN-SLOT) TO MASK-I
    MOVE CPU-BIT-VAL(PIN-SLOT) TO PIN-BYTE-N
    MOVE PIN-BYTE-X TO PIN-MASK(MASK-I:1)
    CALL "sched_setaffinity" USING BY VALUE 0 BY VALUE 128 BY REFERENCE PIN-MASK
        RETURNING CALL-RESULT.
>>END-IF

OPEN-LISTENER.
>>IF LINUX DEFINED
    CALL "__errno_location" RETURNING ERRNO-PTR
    SET ADDRESS OF SYS-ERRNO TO ERRNO-PTR
    CALL "socket" USING BY VALUE AF-INET BY VALUE SOCK-STREAM-NB BY VALUE 0
        RETURNING CALL-RESULT
>>ELSE
    CALL "__error" RETURNING ERRNO-PTR
    SET ADDRESS OF SYS-ERRNO TO ERRNO-PTR
    CALL "socket" USING BY VALUE AF-INET BY VALUE SOCK-STREAM BY VALUE 0
        RETURNING CALL-RESULT
>>END-IF
    IF CALL-INT < 0
        DISPLAY "socket failed " SYS-ERRNO UPON SYSERR
        STOP RUN RETURNING 1
    END-IF
    MOVE CALL-INT TO LFD
    CALL "setsockopt" USING BY VALUE LFD BY VALUE SOL-SOCKET
        BY VALUE SO-REUSEADDR BY REFERENCE OPT-ONE BY VALUE 4
        RETURNING CALL-RESULT
    CALL "setsockopt" USING BY VALUE LFD BY VALUE SOL-SOCKET
        BY VALUE SO-REUSEPORT BY REFERENCE OPT-ONE BY VALUE 4
        RETURNING CALL-RESULT
    CALL "setsockopt" USING BY VALUE LFD BY VALUE IPPROTO-TCP
        BY VALUE TCP-NODELAY BY REFERENCE OPT-ONE BY VALUE 4
        RETURNING CALL-RESULT
>>IF LINUX DEFINED
    CALL "setsockopt" USING BY VALUE LFD BY VALUE IPPROTO-TCP
        BY VALUE TCP-DEFER-ACCEPT BY REFERENCE OPT-ONE BY VALUE 4
        RETURNING CALL-RESULT
>>END-IF
    CALL "bind" USING BY VALUE LFD BY REFERENCE LISTEN-ADDR BY VALUE 16
        RETURNING CALL-RESULT
    IF CALL-INT < 0
        DISPLAY "bind failed " SYS-ERRNO UPON SYSERR
        STOP RUN RETURNING 1
    END-IF
    CALL "listen" USING BY VALUE LFD BY VALUE BACKLOG RETURNING CALL-RESULT
    IF CALL-INT < 0
        DISPLAY "listen failed " SYS-ERRNO UPON SYSERR
        STOP RUN RETURNING 1
    END-IF
>>IF LINUX NOT DEFINED
    CALL "cafecito_nonblock" USING BY VALUE LFD RETURNING CALL-RESULT
    IF CALL-INT < 0
        DISPLAY "nonblock failed" UPON SYSERR
        STOP RUN RETURNING 1
    END-IF
>>END-IF
    .

>>IF LINUX DEFINED
OPEN-EPOLL.
    CALL "epoll_create1" USING BY VALUE 0 RETURNING CALL-RESULT
    IF CALL-INT < 0
        DISPLAY "epoll_create1 failed" UPON SYSERR
        STOP RUN RETURNING 1
    END-IF
    MOVE CALL-INT TO EP-FD
    MOVE LFD TO IN-EVENT-FD
    CALL "epoll_ctl" USING BY VALUE EP-FD BY VALUE EPOLL-CTL-ADD
        BY VALUE LFD BY REFERENCE IN-EVENT RETURNING CALL-RESULT
    IF CALL-INT < 0
        DISPLAY "epoll_ctl failed" UPON SYSERR
        STOP RUN RETURNING 1
    END-IF.

>>ELSE
INIT-POLL.
    MOVE LFD TO SV-FD
    MOVE POLLIN TO SV-EV
    MOVE ZERO TO SV-RV
    MOVE SLOT-RAW TO POLL-ITEM(1)
    MOVE C-ONE TO ACT-COUNT.
>>END-IF

EVENT-LOOP.
>>IF LINUX DEFINED
    PERFORM UNTIL STOP-FLAG = "Y"
>>IF ARM64 DEFINED
        CALL "syscall" USING BY VALUE SYS-EPOLL-PWAIT BY VALUE EP-FD
            BY REFERENCE EV-LIST BY VALUE MAX-EVENTS BY VALUE C-NEG-ONE
            BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
>>ELSE
        CALL "syscall" USING BY VALUE SYS-EPOLL-WAIT BY VALUE EP-FD
            BY REFERENCE EV-LIST BY VALUE MAX-EVENTS BY VALUE C-NEG-ONE
            RETURNING CALL-RESULT
>>END-IF
        MOVE CALL-INT TO NEV
        IF NEV < 0
            EXIT PERFORM CYCLE
        END-IF
        PERFORM VARYING EV-I FROM C-ONE BY 1 UNTIL EV-I > NEV
            MOVE EV-FD(EV-I) TO SOCK
            MOVE "Y" TO SOCK-IN-EP
            IF SOCK = LFD
                *> Accept one waiting connection and read its first request
                *> immediately (TCP_DEFER_ACCEPT delivers data with accept)
                *> before adding to epoll.
                CALL "syscall" USING BY VALUE SYS-ACCEPT4 BY VALUE LFD
                    BY VALUE 0 BY VALUE 0 BY VALUE SOCK-NONBLOCK RETURNING CALL-RESULT
                MOVE CALL-INT TO NFD
                IF NFD < 0
                    EXIT PERFORM CYCLE
                END-IF
                IF NFD >= MAX-FDS
                    CALL "syscall" USING BY VALUE SYS-CLOSE BY VALUE NFD RETURNING CALL-RESULT
                    EXIT PERFORM CYCLE
                END-IF
                MOVE NFD TO SOCK
                MOVE "N" TO SOCK-IN-EP
            ELSE
                *> Close reset/errored sockets directly from epoll flags without
                *> spending a recvfrom syscall that would fail with ECONNRESET.
                IF EV-MASK(EV-I) >= 8
                    MOVE SOCK TO CX
                    ADD 1 TO CX
                    PERFORM CLOSE-CONNECTION
                    EXIT PERFORM CYCLE
                END-IF
            END-IF
            MOVE SOCK TO CX
            ADD 1 TO CX
            MOVE "Y" TO F-HAS-DATA
            IF C-HOLD(CX) = NULL
                CALL "syscall" USING BY VALUE SYS-RECVFROM BY VALUE SOCK
                    BY REFERENCE RBUF BY VALUE RBUF-CAP
                    BY VALUE 0 BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
                IF CALL-INT <= 0
                    IF CALL-INT < 0 AND (SYS-ERRNO = E-AGAIN OR SYS-ERRNO = E-INTR)
                        MOVE "N" TO F-HAS-DATA
                    ELSE
                        PERFORM CLOSE-CONNECTION
                        MOVE "N" TO F-HAS-DATA
                    END-IF
                ELSE
                    MOVE CALL-INT TO RLEN
                    MOVE RLEN TO RLEN-END
                    ADD 1 TO RLEN-END
                    MOVE LF-CHAR TO RBUF(RLEN-END:1)
                    MOVE C-ONE TO RPOS
                END-IF
            ELSE
                PERFORM HANDLE-HELD-CONN
            END-IF
>>ELSE
    PERFORM FOREVER
        CALL "poll" USING BY REFERENCE POLL-AREA BY VALUE ACT-COUNT
            BY VALUE TOUT RETURNING CALL-RESULT
        IF CALL-INT > 0
            MOVE POLL-ITEM(1) TO SLOT-RAW
            IF SV-RV NOT = 0
                PERFORM ACCEPT-ALL-POLL
            END-IF
            MOVE ACT-COUNT TO POLL-K
            PERFORM UNTIL POLL-K < 2
                MOVE POLL-ITEM(POLL-K) TO SLOT-RAW
                IF SV-RV NOT = 0
                    MOVE SV-FD TO SOCK
                    MOVE SOCK TO CX
                    ADD 1 TO CX
                    MOVE "Y" TO F-HAS-DATA
                    IF C-HOLD(CX) = NULL
                        CALL "recv" USING BY VALUE SOCK BY REFERENCE RBUF
                            BY VALUE RBUF-CAP BY VALUE 0 RETURNING CALL-RESULT
                        IF CALL-INT <= 0
                            IF CALL-INT < 0 AND (SYS-ERRNO = E-AGAIN OR SYS-ERRNO = E-INTR)
                                MOVE "N" TO F-HAS-DATA
                            ELSE
                                PERFORM CLOSE-CONNECTION
                                MOVE "N" TO F-HAS-DATA
                            END-IF
                        ELSE
                            MOVE CALL-INT TO RLEN
                            MOVE RLEN TO RLEN-END
                            ADD 1 TO RLEN-END
                            MOVE LF-CHAR TO RBUF(RLEN-END:1)
                            MOVE C-ONE TO RPOS
                        END-IF
                    ELSE
                        PERFORM HANDLE-HELD-CONN
                    END-IF
>>END-IF
            IF F-HAS-DATA = "Y"
                *> Unified single-pass HTTP/1.1 framing, RFC 2324 HTCPCP parsing,
                *> and direct WBUF response assembly with zero hot-path PERFORMs.
                MOVE ZERO TO WLEN
                MOVE "N" TO BLOCKED DEAD CLOSE-AFTER
                PERFORM UNTIL RPOS > RLEN
                    IF WLEN > WBUF-ROOM
                        PERFORM SEND-WBUF
                        IF BLOCKED = "Y" OR DEAD = "Y"
                            EXIT PERFORM
                        END-IF
                    END-IF
                    MOVE "I" TO F-STATE
                    MOVE "N" TO F-CLOSE F-KEEP F-HTTP10 F-BAD-CL F-BREW
                                F-CT-OK F-RL-DONE
                    MOVE ZERO TO G-CNT G-ALC G-BAD G-PLEN
                    MOVE C-NEG-ONE TO F-CLEN
                    MOVE RPOS TO P
                    *> 1. Request method: BREW or POST fast check, otherwise scan to SP/LF.
                    IF RBUF(P:5) = "BREW " OR RBUF(P:5) = "POST "
                        MOVE "Y" TO F-BREW
                        ADD 5 TO P
                    ELSE
                        PERFORM UNTIL RBUF(P:1) = " " OR RBUF(P:1) = X"0A"
                            ADD 1 TO P
                        END-PERFORM
                        IF P > RLEN
                            PERFORM CHECK-HEAD-LIMIT
                            MOVE "Y" TO F-RL-DONE
                        ELSE
                            IF RBUF(P:1) = X"0A"
                                MOVE "N" TO F-POT-KIND
                                ADD 1 TO P
                                MOVE "R" TO F-STATE
                                MOVE "Y" TO F-RL-DONE
                            ELSE
                                ADD 1 TO P
                            END-IF
                        END-IF
                    END-IF
                    *> 2. Request target + HTTP version (single pass for /pot-<digits>
                    *>    and <coffee-scheme>://<any-authority>/pot-<digits>).
                    IF F-RL-DONE = "N"
                        IF RBUF(P:1) = "/"
                            IF RBUF(P:4) = "/pot" AND RBUF(P + 4:1) = "-"
                                ADD 5 TO P
                                MOVE P TO Q
                                MOVE "T" TO F-POT-KIND
                                PERFORM UNTIL RBUF(P:1) < "0" OR RBUF(P:1) > "9"
                                    IF RBUF(P:1) NOT = "0"
                                        MOVE "C" TO F-POT-KIND
                                    END-IF
                                    ADD 1 TO P
                                END-PERFORM
                                IF P = Q OR RBUF(P:1) NOT = " "
                                    MOVE "N" TO F-POT-KIND
                                    PERFORM UNTIL RBUF(P:1) = " " OR RBUF(P:1) = X"0A"
                                        ADD 1 TO P
                                    END-PERFORM
                                END-IF
                            ELSE
                                MOVE "N" TO F-POT-KIND
                                PERFORM UNTIL RBUF(P:1) = " " OR RBUF(P:1) = X"0A"
                                    ADD 1 TO P
                                END-PERFORM
                            END-IF
                        ELSE
                            MOVE P TO T-POS
                            MOVE "N" TO F-POT-KIND
                            PERFORM UNTIL RBUF(P:1) = ":" OR RBUF(P:1) <= " "
                                          OR RBUF(P + 1:1) = ":" OR RBUF(P + 1:1) <= " "
                                          OR RBUF(P + 2:1) = ":" OR RBUF(P + 2:1) <= " "
                                          OR RBUF(P + 3:1) = ":" OR RBUF(P + 3:1) <= " "
                                ADD 4 TO P
                            END-PERFORM
                            PERFORM UNTIL RBUF(P:1) = ":" OR RBUF(P:1) <= " "
                                ADD 1 TO P
                            END-PERFORM
                            IF RBUF(P:1) = ":" AND RBUF(P + 1:2) = "//"
                                MOVE P TO SCHEME-LEN
                                SUBTRACT T-POS FROM SCHEME-LEN
                                *> RFC 2324 section 3: the 23 coffee URI schemes byte for byte.
                                MOVE "N" TO F-SCHEME-OK
                                EVALUATE SCHEME-LEN
                                    WHEN 4
                                        IF RBUF(T-POS:4) = "kafe" OR RBUF(T-POS:4) = "kava"
                                           OR RBUF(T-POS:4) = "kafo" OR RBUF(T-POS:4) = "kohv"
                                            MOVE "Y" TO F-SCHEME-OK
                                        END-IF
                                    WHEN 5
                                        IF RBUF(T-POS:4) = "kahv"
                                            IF RBUF(T-POS + 4:1) = "a" OR RBUF(T-POS + 4:1) = "i"
                                                MOVE "Y" TO F-SCHEME-OK
                                            END-IF
                                        ELSE
                                            IF RBUF(T-POS:4) = "kaff" AND RBUF(T-POS + 4:1) = "e"
                                                MOVE "Y" TO F-SCHEME-OK
                                            END-IF
                                        END-IF
                                    WHEN 6
                                        IF RBUF(T-POS:4) = "koff"
                                            IF RBUF(T-POS + 4:2) = "ie" OR RBUF(T-POS + 4:2) = "ee"
                                                MOVE "Y" TO F-SCHEME-OK
                                            END-IF
                                        ELSE
                                            IF (RBUF(T-POS:4) = "coff" AND RBUF(T-POS + 4:2) = "ee")
                                               OR (RBUF(T-POS:4) = "akei" AND RBUF(T-POS + 4:2) = "ta")
                                                MOVE "Y" TO F-SCHEME-OK
                                            END-IF
                                        END-IF
                                    WHEN 8
                                        IF RBUF(T-POS:8) = "%4Baffee"
                                            MOVE "Y" TO F-SCHEME-OK
                                        END-IF
                                    WHEN 9
                                        IF (RBUF(T-POS:8) = "caf%C3%E" AND RBUF(T-POS + 8:1) = "8")
                                           OR (RBUF(T-POS:8) = "k%C3%A1v" AND RBUF(T-POS + 8:1) = "a")
                                            MOVE "Y" TO F-SCHEME-OK
                                        END-IF
                                    WHEN 15
                                        IF RBUF(T-POS:8) = "q%C3%A6h" AND RBUF(T-POS + 7:8) = "hv%C3%A6"
                                            MOVE "Y" TO F-SCHEME-OK
                                        END-IF
                                    WHEN 18
                                        IF RBUF(T-POS + 2:1) = "5"
                                            IF RBUF(T-POS:8) = "%E5%92%9"
                                               AND RBUF(T-POS + 8:8) = "6%E5%95%"
                                               AND RBUF(T-POS + 16:2) = "A1"
                                                MOVE "Y" TO F-SCHEME-OK
                                            END-IF
                                        ELSE
                                            IF RBUF(T-POS:8) = "%EC%BB%A"
                                               AND RBUF(T-POS + 8:8) = "4%ED%94%"
                                               AND RBUF(T-POS + 16:2) = "BC"
                                                MOVE "Y" TO F-SCHEME-OK
                                            END-IF
                                        END-IF
                                    WHEN 24
                                        EVALUATE RBUF(T-POS + 2:1)
                                            WHEN "9"
                                                IF RBUF(T-POS:8) = "%D9%82%D"
                                                   AND RBUF(T-POS + 8:8) = "9%87%D9%"
                                                   AND RBUF(T-POS + 16:8) = "88%D8%A9"
                                                    MOVE "Y" TO F-SCHEME-OK
                                                END-IF
                                            WHEN "E"
                                                IF RBUF(T-POS:8) = "%CE%BA%C"
                                                   AND RBUF(T-POS + 8:8) = "E%B1%CF%"
                                                   AND RBUF(T-POS + 16:8) = "86%CE%AD"
                                                    MOVE "Y" TO F-SCHEME-OK
                                                END-IF
                                            WHEN "0"
                                                IF RBUF(T-POS:8) = "%D0%BA%D"
                                                   AND RBUF(T-POS + 8:8) = "0%BE%D1%"
                                                   AND RBUF(T-POS + 16:8) = "84%D0%B5"
                                                    MOVE "Y" TO F-SCHEME-OK
                                                END-IF
                                        END-EVALUATE
                                    WHEN 36
                                        EVALUATE RBUF(T-POS + 4:1)
                                            WHEN "A"
                                                IF RBUF(T-POS:8) = "%E0%A4%9"
                                                   AND RBUF(T-POS + 8:8) = "5%E0%A5%"
                                                   AND RBUF(T-POS + 16:8) = "8C%E0%A4"
                                                   AND RBUF(T-POS + 24:8) = "%AB%E0%A"
                                                   AND RBUF(T-POS + 32:4) = "5%80"
                                                    MOVE "Y" TO F-SCHEME-OK
                                                END-IF
                                            WHEN "8"
                                                IF RBUF(T-POS:8) = "%E3%82%B"
                                                   AND RBUF(T-POS + 8:8) = "3%E3%83%"
                                                   AND RBUF(T-POS + 16:8) = "BC%E3%83"
                                                   AND RBUF(T-POS + 24:8) = "%92%E3%8"
                                                   AND RBUF(T-POS + 32:4) = "3%BC"
                                                    MOVE "Y" TO F-SCHEME-OK
                                                END-IF
                                            WHEN "B"
                                                IF RBUF(T-POS:8) = "%E0%B8%8"
                                                   AND RBUF(T-POS + 8:8) = "1%E0%B8%"
                                                   AND RBUF(T-POS + 16:8) = "B2%E0%B9"
                                                   AND RBUF(T-POS + 24:8) = "%81%E0%B"
                                                   AND RBUF(T-POS + 32:4) = "8%9F"
                                                    MOVE "Y" TO F-SCHEME-OK
                                                END-IF
                                        END-EVALUATE
                                END-EVALUATE
                                IF F-SCHEME-OK = "Y"
                                    ADD 3 TO P
                                    *> Skip any authority bytes up to "/" (unrolled 4 bytes).
                                    PERFORM UNTIL RBUF(P:1) = "/" OR RBUF(P:1) <= " "
                                                  OR RBUF(P + 1:1) = "/" OR RBUF(P + 1:1) <= " "
                                                  OR RBUF(P + 2:1) = "/" OR RBUF(P + 2:1) <= " "
                                                  OR RBUF(P + 3:1) = "/" OR RBUF(P + 3:1) <= " "
                                        ADD 4 TO P
                                    END-PERFORM
                                    PERFORM UNTIL RBUF(P:1) = "/" OR RBUF(P:1) <= " "
                                        ADD 1 TO P
                                    END-PERFORM
                                    IF RBUF(P:4) = "/pot" AND RBUF(P + 4:1) = "-"
                                        ADD 5 TO P
                                        MOVE P TO Q
                                        MOVE "T" TO F-POT-KIND
                                        PERFORM UNTIL RBUF(P:1) < "0" OR RBUF(P:1) > "9"
                                            IF RBUF(P:1) NOT = "0"
                                                MOVE "C" TO F-POT-KIND
                                            END-IF
                                            ADD 1 TO P
                                        END-PERFORM
                                        IF P = Q OR RBUF(P:1) NOT = " "
                                            MOVE "N" TO F-POT-KIND
                                        END-IF
                                    END-IF
                                END-IF
                            END-IF
                            IF RBUF(P:1) NOT = " " AND RBUF(P:1) NOT = X"0A"
                                PERFORM UNTIL RBUF(P:1) = " " OR RBUF(P:1) = X"0A"
                                    ADD 1 TO P
                                END-PERFORM
                            END-IF
                        END-IF
                        IF P > RLEN
                            PERFORM CHECK-HEAD-LIMIT
                        ELSE
                            IF RBUF(P:1) = X"0A"
                                MOVE "N" TO F-POT-KIND
                                ADD 1 TO P
                                MOVE "R" TO F-STATE
                            ELSE
                                ADD 1 TO P
                                IF RBUF(P:8) = "HTTP/1.1" AND RBUF(P + 8:2) = X"0D0A"
                                    ADD 10 TO P
                                    IF P > RLEN-END
                                        PERFORM CHECK-HEAD-LIMIT
                                    ELSE
                                        MOVE "R" TO F-STATE
                                    END-IF
                                ELSE
                                    IF RBUF(P:8) = "HTTP/1.0" AND RBUF(P + 8:2) = X"0D0A"
                                        MOVE "Y" TO F-HTTP10
                                        ADD 10 TO P
                                        IF P > RLEN-END
                                            PERFORM CHECK-HEAD-LIMIT
                                        ELSE
                                            MOVE "R" TO F-STATE
                                        END-IF
                                    ELSE
                                        PERFORM UNTIL RBUF(P:1) = X"0A"
                                            ADD 1 TO P
                                        END-PERFORM
                                        IF P > RLEN
                                            PERFORM CHECK-HEAD-LIMIT
                                        ELSE
                                            MOVE P TO Q
                                            IF Q > RPOS AND RBUF(Q - 1:1) = X"0D"
                                                SUBTRACT 1 FROM Q
                                            END-IF
                                            MOVE Q TO S
                                            SUBTRACT RPOS FROM S
                                            IF S >= 8
                                                SUBTRACT 8 FROM Q
                                                IF RBUF(Q:8) = "HTTP/1.0"
                                                    MOVE "Y" TO F-HTTP10
                                                END-IF
                                            END-IF
                                            ADD 1 TO P
                                            IF P > RLEN-END
                                                PERFORM CHECK-HEAD-LIMIT
                                            ELSE
                                                MOVE "R" TO F-STATE
                                            END-IF
                                        END-IF
                                    END-IF
                                END-IF
                            END-IF
                        END-IF
                    END-IF
                    *> 3. Header lines in any order until blank line (CRLF or LF),
                    *>    parsing Accept-Additions in a single pass.
                    IF F-STATE = "R"
                        PERFORM FOREVER
                            IF P > RLEN
                                PERFORM CHECK-HEAD-LIMIT
                                EXIT PERFORM
                            END-IF
                            EVALUATE RBUF(P:1)
                                WHEN X"0D"
                                    IF P >= RLEN
                                        PERFORM CHECK-HEAD-LIMIT
                                        EXIT PERFORM
                                    END-IF
                                    IF RBUF(P + 1:1) = X"0A"
                                        ADD 2 TO P
                                        MOVE "H" TO F-STATE
                                        EXIT PERFORM
                                    END-IF
                                    ADD 1 TO P
                                    PERFORM UNTIL RBUF(P:1) = X"0A"
                                        ADD 1 TO P
                                    END-PERFORM
                                    ADD 1 TO P
                                WHEN X"0A"
                                    ADD 1 TO P
                                    MOVE "H" TO F-STATE
                                    EXIT PERFORM
                                WHEN "C"
                                    IF RBUF(P:8) = "Content-"
                                        IF RBUF(P + 8:4) = "Type" AND RBUF(P + 12:1) = ":"
                                            ADD 13 TO P
                                            IF RBUF(P:1) = " "
                                                ADD 1 TO P
                                            END-IF
                                            IF RBUF(P:8) = "message/"
                                               AND RBUF(P + 8:8) = "coffeepo"
                                               AND RBUF(P + 11:8) = "feepot" & X"0D0A"
                                                MOVE "Y" TO F-CT-OK
                                                ADD 19 TO P
                                            ELSE
                                                IF RBUF(P:8) = "applicat"
                                                   AND RBUF(P + 8:8) = "ion/coff"
                                                   AND RBUF(P + 16:8) = "ee-pot-c"
                                                   AND RBUF(P + 24:8) = "ommand" & X"0D0A"
                                                    MOVE "Y" TO F-CT-OK
                                                    ADD 32 TO P
                                                ELSE
                                                    PERFORM TAKE-CONTENT-TYPE-SLOW
                                                END-IF
                                            END-IF
                                        ELSE
                                            IF RBUF(P + 8:4) = "Leng"
                                               AND RBUF(P + 12:2) = "th"
                                               AND RBUF(P + 14:1) = ":"
                                                ADD 15 TO P
                                                IF RBUF(P:1) = " "
                                                    ADD 1 TO P
                                                END-IF
                                                IF RBUF(P:1) >= "0" AND RBUF(P:1) <= "9"
                                                   AND RBUF(P + 1:2) = X"0D0A"
                                                    MOVE RBUF(P:1) TO CH-X
                                                    MOVE ZERO TO NUM-VAL
                                                    ADD CH-N TO NUM-VAL
                                                    SUBTRACT 48 FROM NUM-VAL
                                                    ADD 3 TO P
                                                    IF P <= RLEN-END
                                                        IF F-CLEN >= 0 AND F-CLEN NOT = NUM-VAL
                                                            MOVE "Y" TO F-BAD-CL
                                                        ELSE
                                                            MOVE NUM-VAL TO F-CLEN
                                                        END-IF
                                                    END-IF
                                                ELSE
                                                    PERFORM PARSE-CL-VAL-SLOW
                                                END-IF
                                            ELSE
                                                PERFORM PARSE-HEADER-CI
                                            END-IF
                                        END-IF
                                    ELSE
                                        IF RBUF(P:8) = "Connecti"
                                           AND RBUF(P + 8:2) = "on"
                                           AND RBUF(P + 10:1) = ":"
                                            ADD 11 TO P
                                            PERFORM PARSE-CONN-VAL
                                        ELSE
                                            PERFORM PARSE-HEADER-CI
                                        END-IF
                                    END-IF
                                WHEN "A"
                                    IF RBUF(P:8) = "Accept-A"
                                       AND RBUF(P + 8:8) = "dditions"
                                       AND RBUF(P + 16:1) = ":"
                                        ADD 17 TO P
                                        IF F-POT-KIND = "T" OR G-BAD = 1
                                                PERFORM UNTIL RBUF(P:1) = X"0A" OR RBUF(P + 1:1) = X"0A"
                                                              OR RBUF(P + 2:1) = X"0A" OR RBUF(P + 3:1) = X"0A"
                                                              OR RBUF(P + 4:1) = X"0A" OR RBUF(P + 5:1) = X"0A"
                                                              OR RBUF(P + 6:1) = X"0A" OR RBUF(P + 7:1) = X"0A"
                                                    ADD 8 TO P
                                                END-PERFORM
                                                PERFORM UNTIL RBUF(P:1) = X"0A"
                                                    ADD 1 TO P
                                                END-PERFORM
                                                ADD 1 TO P
                                            ELSE
                                                PERFORM FOREVER
                                                    IF RBUF(P:1) = " "
                                                        ADD 1 TO P
                                                    END-IF
                                                    IF RBUF(P:1) = " " OR RBUF(P:1) = X"09" OR RBUF(P:1) = X"0D"
                                                        PERFORM UNTIL RBUF(P:1) NOT = " "
                                                                      AND RBUF(P:1) NOT = X"09"
                                                                      AND RBUF(P:1) NOT = X"0D"
                                                            ADD 1 TO P
                                                        END-PERFORM
                                                    END-IF
                                                    IF RBUF(P:1) = X"0A"
                                                        ADD 1 TO P
                                                        EXIT PERFORM
                                                    END-IF
                                                    IF RBUF(P:1) = ","
                                                        ADD 1 TO P
                                                        EXIT PERFORM CYCLE
                                                    END-IF
                                                    MOVE P TO G-S
                                                    ADD 3 TO G-S
                                                    IF G-S > RLEN-END
                                                        MOVE C-ONE TO G-BAD
                                                        PERFORM UNTIL RBUF(P:1) = X"0A"
                                                            ADD 1 TO P
                                                        END-PERFORM
                                                        ADD 1 TO P
                                                        EXIT PERFORM
                                                    END-IF
                                                    MOVE RBUF(P:1) TO G-C0-X
                                                    MOVE RBUF(P + 2:1) TO G-C2-X
                                                    MOVE G-HASH-T0(G-C0-N + 1) TO G-H
                                                    ADD G-HASH-T2(G-C2-N + 1) TO G-H
                                                    MOVE G-HASH-ID(G-H) TO G-ID
                                                    IF G-ID = 0
                                                        MOVE C-ONE TO G-BAD
                                                        PERFORM UNTIL RBUF(P:1) = X"0A" OR RBUF(P + 1:1) = X"0A"
                                                                      OR RBUF(P + 2:1) = X"0A" OR RBUF(P + 3:1) = X"0A"
                                                                      OR RBUF(P + 4:1) = X"0A" OR RBUF(P + 5:1) = X"0A"
                                                                      OR RBUF(P + 6:1) = X"0A" OR RBUF(P + 7:1) = X"0A"
                                                            ADD 8 TO P
                                                        END-PERFORM
                                                        PERFORM UNTIL RBUF(P:1) = X"0A"
                                                            ADD 1 TO P
                                                        END-PERFORM
                                                        ADD 1 TO P
                                                        EXIT PERFORM
                                                    END-IF
                                                    MOVE G-MLEN(G-ID) TO G-NLEN
                                                    MOVE P TO G-S
                                                    ADD G-NLEN TO G-S
                                                    IF G-S > RLEN-END
                                                        MOVE C-ONE TO G-BAD
                                                        PERFORM UNTIL RBUF(P:1) = X"0A"
                                                            ADD 1 TO P
                                                        END-PERFORM
                                                        ADD 1 TO P
                                                        EXIT PERFORM
                                                    END-IF
                                                    IF G-NLEN >= 8
                                                        SUBTRACT 8 FROM G-S
                                                        IF RBUF(P:8) NOT = G-MH8(G-ID)
                                                           OR RBUF(G-S:8) NOT = G-MT8(G-ID)
                                                            MOVE C-ONE TO G-BAD
                                                        END-IF
                                                    ELSE
                                                        IF G-NLEN >= 4
                                                            SUBTRACT 4 FROM G-S
                                                            IF RBUF(P:4) NOT = G-MH4(G-ID)
                                                               OR RBUF(G-S:4) NOT = G-MT4(G-ID)
                                                                MOVE C-ONE TO G-BAD
                                                            END-IF
                                                        ELSE
                                                            IF RBUF(P:2) NOT = "Ru" OR RBUF(P + 2:1) NOT = "m"
                                                                MOVE C-ONE TO G-BAD
                                                            END-IF
                                                        END-IF
                                                    END-IF
                                                    IF G-BAD = 1
                                                        PERFORM UNTIL RBUF(P:1) = X"0A" OR RBUF(P + 1:1) = X"0A"
                                                                      OR RBUF(P + 2:1) = X"0A" OR RBUF(P + 3:1) = X"0A"
                                                                      OR RBUF(P + 4:1) = X"0A" OR RBUF(P + 5:1) = X"0A"
                                                                      OR RBUF(P + 6:1) = X"0A" OR RBUF(P + 7:1) = X"0A"
                                                            ADD 8 TO P
                                                        END-PERFORM
                                                        PERFORM UNTIL RBUF(P:1) = X"0A"
                                                            ADD 1 TO P
                                                        END-PERFORM
                                                        ADD 1 TO P
                                                        EXIT PERFORM
                                                    END-IF
                                                    ADD G-NLEN TO P
                                                    IF RBUF(P:1) = " " OR RBUF(P:1) = X"09" OR RBUF(P:1) = X"0D"
                                                        PERFORM UNTIL RBUF(P:1) NOT = " "
                                                                      AND RBUF(P:1) NOT = X"09"
                                                                      AND RBUF(P:1) NOT = X"0D"
                                                            ADD 1 TO P
                                                        END-PERFORM
                                                    END-IF
                                                    MOVE C-ONE-MILLION TO G-Q
                                                    IF RBUF(P:1) = ","
                                                        ADD 1 TO P
                                                    ELSE
                                                        IF RBUF(P:1) = ";"
                                                            PERFORM UNTIL RBUF(P:1) NOT = ";"
                                                                ADD 1 TO P
                                                                IF RBUF(P:1) = " "
                                                                    ADD 1 TO P
                                                                END-IF
                                                                IF RBUF(P:1) = " " OR RBUF(P:1) = X"09" OR RBUF(P:1) = X"0D"
                                                                    PERFORM UNTIL RBUF(P:1) NOT = " "
                                                                                  AND RBUF(P:1) NOT = X"09"
                                                                                  AND RBUF(P:1) NOT = X"0D"
                                                                        ADD 1 TO P
                                                                    END-PERFORM
                                                                END-IF
                                                                MOVE P TO G-S
                                                                ADD 5 TO G-S
                                                                IF G-S <= RLEN-END AND RBUF(P:4) = "q=0."
                                                                    MOVE RBUF(P + 4:1) TO G-DG-X
                                                                    IF G-DG-N >= 48 AND G-DG-N <= 57
                                                                       AND (RBUF(G-S:1) = "," OR RBUF(G-S:1) = ";"
                                                                            OR RBUF(G-S:1) = X"0D" OR RBUF(G-S:1) = X"0A"
                                                                            OR RBUF(G-S:1) = " " OR RBUF(G-S:1) = X"09")
                                                                        MOVE G-TENTHS(G-DG-N - 47) TO G-Q
                                                                        MOVE G-S TO P
                                                                        IF RBUF(P:1) = " " OR RBUF(P:1) = X"09" OR RBUF(P:1) = X"0D"
                                                                            PERFORM UNTIL RBUF(P:1) NOT = " "
                                                                                          AND RBUF(P:1) NOT = X"09"
                                                                                          AND RBUF(P:1) NOT = X"0D"
                                                                                ADD 1 TO P
                                                                            END-PERFORM
                                                                        END-IF
                                                                        IF RBUF(P:1) NOT = "," AND RBUF(P:1) NOT = ";"
                                                                           AND RBUF(P:1) NOT = X"0A"
                                                                            PERFORM SKIP-TO-PARAM-END-LINE
                                                                        END-IF
                                                                    ELSE
                                                                        PERFORM PARSE-PARAM-GENERAL-LINE
                                                                    END-IF
                                                                ELSE
                                                                    PERFORM PARSE-PARAM-GENERAL-LINE
                                                                END-IF
                                                            END-PERFORM
                                                            IF RBUF(P:1) = ","
                                                                ADD 1 TO P
                                                            END-IF
                                                        ELSE
                                                            IF RBUF(P:1) NOT = X"0A"
                                                                MOVE C-ONE TO G-BAD
                                                                PERFORM UNTIL RBUF(P:1) = X"0A" OR RBUF(P + 1:1) = X"0A"
                                                                              OR RBUF(P + 2:1) = X"0A" OR RBUF(P + 3:1) = X"0A"
                                                                              OR RBUF(P + 4:1) = X"0A" OR RBUF(P + 5:1) = X"0A"
                                                                              OR RBUF(P + 6:1) = X"0A" OR RBUF(P + 7:1) = X"0A"
                                                                    ADD 8 TO P
                                                                END-PERFORM
                                                                PERFORM UNTIL RBUF(P:1) = X"0A"
                                                                    ADD 1 TO P
                                                                END-PERFORM
                                                                ADD 1 TO P
                                                                EXIT PERFORM
                                                            END-IF
                                                        END-IF
                                                    END-IF
                                                    IF G-Q > 0 AND G-CNT < MAX-CUP
                                                        ADD 1 TO G-CNT
                                                        MOVE G-ID TO G-CUP-ID(G-CNT)
                                                        MOVE G-Q TO G-CUP-Q(G-CNT)
                                                        IF G-CNT > 1
                                                            ADD 2 TO G-PLEN
                                                        END-IF
                                                        ADD G-NLEN TO G-PLEN
                                                        IF G-ID >= 11
                                                            MOVE C-ONE TO G-ALC
                                                        END-IF
                                                    END-IF
                                                    IF RBUF(P:1) = X"0A"
                                                        ADD 1 TO P
                                                        EXIT PERFORM
                                                    END-IF
                                                END-PERFORM
                                        END-IF
                                    ELSE
                                        PERFORM PARSE-HEADER-CI
                                    END-IF
                                WHEN "c"
                                    PERFORM PARSE-HEADER-CI
                                WHEN "a"
                                    PERFORM PARSE-HEADER-CI
                                WHEN " "
                                    PERFORM PARSE-HEADER-CI
                                WHEN X"09"
                                    PERFORM PARSE-HEADER-CI
                                WHEN OTHER
                                    *> Skip any other header (Host, User-Agent, X-*, etc.) uniformly.
                                    ADD 1 TO P
                                    PERFORM UNTIL RBUF(P:1) = X"0A" OR RBUF(P + 1:1) = X"0A"
                                                  OR RBUF(P + 2:1) = X"0A" OR RBUF(P + 3:1) = X"0A"
                                                  OR RBUF(P + 4:1) = X"0A" OR RBUF(P + 5:1) = X"0A"
                                                  OR RBUF(P + 6:1) = X"0A" OR RBUF(P + 7:1) = X"0A"
                                        ADD 8 TO P
                                    END-PERFORM
                                    PERFORM UNTIL RBUF(P:1) = X"0A"
                                        ADD 1 TO P
                                    END-PERFORM
                                    ADD 1 TO P
                            END-EVALUATE
                            IF F-BAD-CL = "Y"
                                MOVE "B" TO F-STATE
                                EXIT PERFORM
                            END-IF
                            IF P > RLEN-END
                                PERFORM CHECK-HEAD-LIMIT
                                EXIT PERFORM
                            END-IF
                        END-PERFORM
                    END-IF
                    IF F-STATE = "I"
                        EXIT PERFORM
                    END-IF
                    IF F-STATE = "B"
                        PERFORM BUILD-400-WBUF
                        MOVE "Y" TO CLOSE-AFTER
                        EXIT PERFORM
                    END-IF
                    IF F-CLEN < 0
                        MOVE ZERO TO F-CLEN
                    END-IF
                    MOVE P TO HEAD-LEN
                    SUBTRACT RPOS FROM HEAD-LEN
                    MOVE HEAD-LEN TO F-NEED
                    ADD F-CLEN TO F-NEED
                    IF F-NEED > SLICE-CAP OR F-NEED < 1
                        PERFORM BUILD-400-WBUF
                        MOVE "Y" TO CLOSE-AFTER
                        EXIT PERFORM
                    END-IF
                    MOVE RPOS TO BODY-END
                    ADD F-NEED TO BODY-END
                    IF BODY-END > RLEN-END
                        EXIT PERFORM
                    END-IF
                    IF F-HTTP10 = "Y" AND F-KEEP = "N"
                        MOVE "Y" TO F-CLOSE
                    END-IF
                    *> 4. Build response directly into WBUF(WLEN + 1:).
                    IF F-POT-KIND = "N"
                        PERFORM BUILD-400-WBUF
                    ELSE
                            IF F-POT-KIND = "T"
                                MOVE HDR-418 TO WBUF(WLEN + 1:80)
                                ADD 69 TO WLEN
                                MOVE C-FIFTEEN TO G-PLEN
                                MOVE DEC-PAIR(G-PLEN + 1) TO WBUF(WLEN + 1:2)
                                ADD 2 TO WLEN
                                MOVE HDR-END TO WBUF(WLEN + 1:4)
                                ADD 4 TO WLEN
                                MOVE BODY-TEAPOT TO WBUF(WLEN + 1:15)
                                ADD 15 TO WLEN
                            ELSE
                                IF F-BREW NOT = "Y" OR F-CT-OK NOT = "Y"
                                    PERFORM BUILD-400-WBUF
                                ELSE
                                    IF G-BAD = 1
                                        *> Compute RFC 2324 menu length and join all 14 names directly into WBUF.
                                        MOVE ZERO TO G-PLEN
                                        PERFORM VARYING G-MENU-I FROM C-ONE BY 1 UNTIL G-MENU-I > 14
                                            IF G-MENU-I > 1
                                                ADD 2 TO G-PLEN
                                            END-IF
                                            ADD G-MLEN(G-MENU-I) TO G-PLEN
                                        END-PERFORM
                                        MOVE HDR-406 TO WBUF(WLEN + 1:80)
                                        ADD 71 TO WLEN
                                        IF G-PLEN >= 100 AND G-PLEN < 200
                                            MOVE DEC-DIGITS(2:1) TO WBUF(WLEN + 1:1)
                                            MOVE DEC-PAIR(G-PLEN - 99) TO WBUF(WLEN + 2:2)
                                            ADD 3 TO WLEN
                                        ELSE
                                            PERFORM WRITE-CL-GENERAL-WBUF
                                        END-IF
                                        MOVE HDR-END TO WBUF(WLEN + 1:4)
                                        ADD 4 TO WLEN
                                        MOVE G-MPAD(1) TO WBUF(WLEN + 1:16)
                                        ADD G-MLEN(1) TO WLEN
                                        PERFORM VARYING G-MENU-I FROM C-TWO BY 1 UNTIL G-MENU-I > 14
                                            MOVE COMMA-SP TO WBUF(WLEN + 1:2)
                                            ADD 2 TO WLEN
                                            MOVE G-MPAD(G-MENU-I) TO WBUF(WLEN + 1:16)
                                            ADD G-MLEN(G-MENU-I) TO WLEN
                                        END-PERFORM
                                    ELSE
                                        IF F-CLEN = 4 AND RBUF(P:4) = "stop"
                                            IF G-ALC = 1
                                                MOVE HDR-200-NO TO WBUF(WLEN + 1:80)
                                                ADD 69 TO WLEN
                                            ELSE
                                                MOVE HDR-200-AWAKE TO WBUF(WLEN + 1:80)
                                                ADD 80 TO WLEN
                                            END-IF
                                            MOVE C-SEVEN TO G-PLEN
                                            MOVE DEC-DIGITS(G-PLEN + 1:1) TO WBUF(WLEN + 1:1)
                                            ADD 1 TO WLEN
                                            MOVE HDR-END TO WBUF(WLEN + 1:4)
                                            ADD 4 TO WLEN
                                            MOVE BODY-STOPPED TO WBUF(WLEN + 1:7)
                                            ADD 7 TO WLEN
                                        ELSE
                                            EVALUATE G-CNT
                                                WHEN 0
                                                    MOVE HDR-200-AWAKE TO WBUF(WLEN + 1:80)
                                                    ADD 80 TO WLEN
                                                    MOVE C-FIVE TO G-PLEN
                                                    MOVE DEC-DIGITS(G-PLEN + 1:1) TO WBUF(WLEN + 1:1)
                                                    ADD 1 TO WLEN
                                                    MOVE HDR-END TO WBUF(WLEN + 1:4)
                                                    ADD 4 TO WLEN
                                                    MOVE BODY-BLACK TO WBUF(WLEN + 1:5)
                                                    ADD 5 TO WLEN
                                                WHEN 1
                                                    IF G-ALC = 1
                                                        MOVE HDR-200-NO TO WBUF(WLEN + 1:80)
                                                        ADD 69 TO WLEN
                                                    ELSE
                                                        MOVE HDR-200-AWAKE TO WBUF(WLEN + 1:80)
                                                        ADD 80 TO WLEN
                                                    END-IF
                                                    IF G-PLEN < 10
                                                        MOVE DEC-DIGITS(G-PLEN + 1:1) TO WBUF(WLEN + 1:1)
                                                        ADD 1 TO WLEN
                                                    ELSE
                                                        MOVE DEC-PAIR(G-PLEN + 1) TO WBUF(WLEN + 1:2)
                                                        ADD 2 TO WLEN
                                                    END-IF
                                                    MOVE HDR-END TO WBUF(WLEN + 1:4)
                                                    ADD 4 TO WLEN
                                                    MOVE G-CUP-ID(1) TO G-ID
                                                    MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
                                                    ADD G-PLEN TO WLEN
                                                WHEN 2
                                                    IF G-CUP-Q(1) < G-CUP-Q(2)
                                                        MOVE G-CUP-ID(1) TO G-TI
                                                        MOVE G-CUP-ID(2) TO G-CUP-ID(1)
                                                        MOVE G-TI TO G-CUP-ID(2)
                                                    END-IF
                                                    IF G-ALC = 1
                                                        MOVE HDR-200-NO TO WBUF(WLEN + 1:80)
                                                        ADD 69 TO WLEN
                                                    ELSE
                                                        MOVE HDR-200-AWAKE TO WBUF(WLEN + 1:80)
                                                        ADD 80 TO WLEN
                                                    END-IF
                                                    IF G-PLEN < 10
                                                        MOVE DEC-DIGITS(G-PLEN + 1:1) TO WBUF(WLEN + 1:1)
                                                        ADD 1 TO WLEN
                                                    ELSE
                                                        MOVE DEC-PAIR(G-PLEN + 1) TO WBUF(WLEN + 1:2)
                                                        ADD 2 TO WLEN
                                                    END-IF
                                                    MOVE HDR-END TO WBUF(WLEN + 1:4)
                                                    ADD 4 TO WLEN
                                                    MOVE G-CUP-ID(1) TO G-ID
                                                    MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
                                                    ADD G-MLEN(G-ID) TO WLEN
                                                    MOVE COMMA-SP TO WBUF(WLEN + 1:2)
                                                    ADD 2 TO WLEN
                                                    MOVE G-CUP-ID(2) TO G-ID
                                                    MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
                                                    ADD G-MLEN(G-ID) TO WLEN
                                                WHEN 3
                                                    *> Stable 3-item adjacent-swap network: (1,2), (2,3), (1,2).
                                                    IF G-CUP-Q(1) < G-CUP-Q(2)
                                                        MOVE G-CUP-ID(1) TO G-TI
                                                        MOVE G-CUP-ID(2) TO G-CUP-ID(1)
                                                        MOVE G-TI TO G-CUP-ID(2)
                                                        MOVE G-CUP-Q(1) TO G-TQ
                                                        MOVE G-CUP-Q(2) TO G-CUP-Q(1)
                                                        MOVE G-TQ TO G-CUP-Q(2)
                                                    END-IF
                                                    IF G-CUP-Q(2) < G-CUP-Q(3)
                                                        MOVE G-CUP-ID(2) TO G-TI
                                                        MOVE G-CUP-ID(3) TO G-CUP-ID(2)
                                                        MOVE G-TI TO G-CUP-ID(3)
                                                        MOVE G-CUP-Q(2) TO G-TQ
                                                        MOVE G-CUP-Q(3) TO G-CUP-Q(2)
                                                        MOVE G-TQ TO G-CUP-Q(3)
                                                    END-IF
                                                    IF G-CUP-Q(1) < G-CUP-Q(2)
                                                        MOVE G-CUP-ID(1) TO G-TI
                                                        MOVE G-CUP-ID(2) TO G-CUP-ID(1)
                                                        MOVE G-TI TO G-CUP-ID(2)
                                                    END-IF
                                                    IF G-ALC = 1
                                                        MOVE HDR-200-NO TO WBUF(WLEN + 1:80)
                                                        ADD 69 TO WLEN
                                                    ELSE
                                                        MOVE HDR-200-AWAKE TO WBUF(WLEN + 1:80)
                                                        ADD 80 TO WLEN
                                                    END-IF
                                                    MOVE DEC-PAIR(G-PLEN + 1) TO WBUF(WLEN + 1:2)
                                                    ADD 2 TO WLEN
                                                    MOVE HDR-END TO WBUF(WLEN + 1:4)
                                                    ADD 4 TO WLEN
                                                    MOVE G-CUP-ID(1) TO G-ID
                                                    MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
                                                    ADD G-MLEN(G-ID) TO WLEN
                                                    MOVE COMMA-SP TO WBUF(WLEN + 1:2)
                                                    ADD 2 TO WLEN
                                                    MOVE G-CUP-ID(2) TO G-ID
                                                    MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
                                                    ADD G-MLEN(G-ID) TO WLEN
                                                    MOVE COMMA-SP TO WBUF(WLEN + 1:2)
                                                    ADD 2 TO WLEN
                                                    MOVE G-CUP-ID(3) TO G-ID
                                                    MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
                                                    ADD G-MLEN(G-ID) TO WLEN
                                                WHEN 4
                                                    *> Stable 4-item adjacent-swap network.
                                                    IF G-CUP-Q(1) < G-CUP-Q(2)
                                                        MOVE G-CUP-ID(1) TO G-TI
                                                        MOVE G-CUP-ID(2) TO G-CUP-ID(1)
                                                        MOVE G-TI TO G-CUP-ID(2)
                                                        MOVE G-CUP-Q(1) TO G-TQ
                                                        MOVE G-CUP-Q(2) TO G-CUP-Q(1)
                                                        MOVE G-TQ TO G-CUP-Q(2)
                                                    END-IF
                                                    IF G-CUP-Q(2) < G-CUP-Q(3)
                                                        MOVE G-CUP-ID(2) TO G-TI
                                                        MOVE G-CUP-ID(3) TO G-CUP-ID(2)
                                                        MOVE G-TI TO G-CUP-ID(3)
                                                        MOVE G-CUP-Q(2) TO G-TQ
                                                        MOVE G-CUP-Q(3) TO G-CUP-Q(2)
                                                        MOVE G-TQ TO G-CUP-Q(3)
                                                    END-IF
                                                    IF G-CUP-Q(3) < G-CUP-Q(4)
                                                        MOVE G-CUP-ID(3) TO G-TI
                                                        MOVE G-CUP-ID(4) TO G-CUP-ID(3)
                                                        MOVE G-TI TO G-CUP-ID(4)
                                                        MOVE G-CUP-Q(3) TO G-TQ
                                                        MOVE G-CUP-Q(4) TO G-CUP-Q(3)
                                                        MOVE G-TQ TO G-CUP-Q(4)
                                                    END-IF
                                                    IF G-CUP-Q(1) < G-CUP-Q(2)
                                                        MOVE G-CUP-ID(1) TO G-TI
                                                        MOVE G-CUP-ID(2) TO G-CUP-ID(1)
                                                        MOVE G-TI TO G-CUP-ID(2)
                                                        MOVE G-CUP-Q(1) TO G-TQ
                                                        MOVE G-CUP-Q(2) TO G-CUP-Q(1)
                                                        MOVE G-TQ TO G-CUP-Q(2)
                                                    END-IF
                                                    IF G-CUP-Q(2) < G-CUP-Q(3)
                                                        MOVE G-CUP-ID(2) TO G-TI
                                                        MOVE G-CUP-ID(3) TO G-CUP-ID(2)
                                                        MOVE G-TI TO G-CUP-ID(3)
                                                        MOVE G-CUP-Q(2) TO G-TQ
                                                        MOVE G-CUP-Q(3) TO G-CUP-Q(2)
                                                        MOVE G-TQ TO G-CUP-Q(3)
                                                    END-IF
                                                    IF G-CUP-Q(1) < G-CUP-Q(2)
                                                        MOVE G-CUP-ID(1) TO G-TI
                                                        MOVE G-CUP-ID(2) TO G-CUP-ID(1)
                                                        MOVE G-TI TO G-CUP-ID(2)
                                                    END-IF
                                                    IF G-ALC = 1
                                                        MOVE HDR-200-NO TO WBUF(WLEN + 1:80)
                                                        ADD 69 TO WLEN
                                                    ELSE
                                                        MOVE HDR-200-AWAKE TO WBUF(WLEN + 1:80)
                                                        ADD 80 TO WLEN
                                                    END-IF
                                                    MOVE DEC-PAIR(G-PLEN + 1) TO WBUF(WLEN + 1:2)
                                                    ADD 2 TO WLEN
                                                    MOVE HDR-END TO WBUF(WLEN + 1:4)
                                                    ADD 4 TO WLEN
                                                    MOVE G-CUP-ID(1) TO G-ID
                                                    MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
                                                    ADD G-MLEN(G-ID) TO WLEN
                                                    MOVE COMMA-SP TO WBUF(WLEN + 1:2)
                                                    ADD 2 TO WLEN
                                                    MOVE G-CUP-ID(2) TO G-ID
                                                    MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
                                                    ADD G-MLEN(G-ID) TO WLEN
                                                    MOVE COMMA-SP TO WBUF(WLEN + 1:2)
                                                    ADD 2 TO WLEN
                                                    MOVE G-CUP-ID(3) TO G-ID
                                                    MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
                                                    ADD G-MLEN(G-ID) TO WLEN
                                                    MOVE COMMA-SP TO WBUF(WLEN + 1:2)
                                                    ADD 2 TO WLEN
                                                    MOVE G-CUP-ID(4) TO G-ID
                                                    MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
                                                    ADD G-MLEN(G-ID) TO WLEN
                                                WHEN OTHER
                                                    PERFORM BUILD-200-MANY-WBUF
                                            END-EVALUATE
                                        END-IF
                                    END-IF
                                END-IF
                            END-IF
                        END-IF
                    ADD F-NEED TO RPOS
                    IF F-CLOSE = "Y"
                        MOVE "Y" TO CLOSE-AFTER
                        EXIT PERFORM
                    END-IF
                END-PERFORM
                *> 5. Fast direct send from WBUF (zero copies for both single and pipelined).
                IF DEAD = "N" AND CLOSE-AFTER = "N" AND RPOS > RLEN
                   AND BLOCKED = "N" AND WLEN > 0
>>IF LINUX DEFINED
                    CALL "syscall" USING BY VALUE SYS-SENDTO BY VALUE SOCK
                        BY REFERENCE WBUF BY VALUE WLEN BY VALUE MSG-NOSIGNAL
                        BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
>>ELSE
                    CALL "send" USING BY VALUE SOCK BY REFERENCE WBUF
                        BY VALUE WLEN BY VALUE 0 RETURNING CALL-RESULT
>>END-IF
                    IF CALL-INT NOT = WLEN
                        PERFORM FINISH-SEND-WBUF
                        IF DEAD = "Y"
                            PERFORM CLOSE-CONNECTION
                        END-IF
                    END-IF
                ELSE
                    PERFORM FINISH-CONN-SLOW
                END-IF
            END-IF
>>IF LINUX DEFINED
            IF SOCK-IN-EP = "N"
                MOVE SOCK TO IN-EVENT-FD
                CALL "epoll_ctl" USING BY VALUE EP-FD BY VALUE EPOLL-CTL-ADD
                    BY VALUE SOCK BY REFERENCE IN-EVENT RETURNING CALL-RESULT
                IF CALL-INT < 0
                    PERFORM CLOSE-CONNECTION
                END-IF
            END-IF
        END-PERFORM
    END-PERFORM.
>>ELSE
                END-IF
                SUBTRACT 1 FROM POLL-K
            END-PERFORM
        END-IF
    END-PERFORM.

ACCEPT-ALL-POLL.
    PERFORM FOREVER
        CALL "accept" USING BY VALUE LFD BY VALUE 0 BY VALUE 0
            RETURNING CALL-RESULT
        MOVE CALL-INT TO NFD
        IF NFD < 0
            EXIT PERFORM
        END-IF
        IF NFD >= MAX-FDS OR ACT-COUNT >= MAX-POLL
            CALL "close" USING BY VALUE NFD RETURNING CALL-RESULT
        ELSE
            CALL "cafecito_nonblock" USING BY VALUE NFD RETURNING CALL-RESULT
            IF CALL-INT < 0
                CALL "close" USING BY VALUE NFD RETURNING CALL-RESULT
            ELSE
                CALL "setsockopt" USING BY VALUE NFD BY VALUE IPPROTO-TCP
                    BY VALUE TCP-NODELAY BY REFERENCE OPT-ONE BY VALUE 4
                    RETURNING CALL-RESULT
                ADD 1 TO ACT-COUNT
                MOVE NFD TO SV-FD
                MOVE POLLIN TO SV-EV
                MOVE ZERO TO SV-RV
                MOVE SLOT-RAW TO POLL-ITEM(ACT-COUNT)
                MOVE NFD TO CX
                ADD 1 TO CX
                MOVE ACT-COUNT TO C-PNUM(CX)
            END-IF
        END-IF
    END-PERFORM.
>>END-IF

*> -- Cold I/O and connection lifecycle helpers ----------------------------
>>IF LINUX DEFINED
WATCH-IN.
    MOVE SOCK TO IN-EVENT-FD
    CALL "epoll_ctl" USING BY VALUE EP-FD BY VALUE EPOLL-CTL-MOD
        BY VALUE SOCK BY REFERENCE IN-EVENT RETURNING CALL-RESULT.

WATCH-OUT.
    MOVE SOCK TO OUT-EVENT-FD
    IF SOCK-IN-EP = "N"
        CALL "epoll_ctl" USING BY VALUE EP-FD BY VALUE EPOLL-CTL-ADD
            BY VALUE SOCK BY REFERENCE OUT-EVENT RETURNING CALL-RESULT
        MOVE "Y" TO SOCK-IN-EP
        IF CALL-INT < 0
            MOVE "Y" TO DEAD
        END-IF
    ELSE
        CALL "epoll_ctl" USING BY VALUE EP-FD BY VALUE EPOLL-CTL-MOD
            BY VALUE SOCK BY REFERENCE OUT-EVENT RETURNING CALL-RESULT
    END-IF.
>>ELSE
WATCH-IN.
    MOVE C-PNUM(CX) TO PNUM
    IF PNUM > 1
        MOVE SOCK TO SV-FD
        MOVE POLLIN TO SV-EV
        MOVE ZERO TO SV-RV
        MOVE SLOT-RAW TO POLL-ITEM(PNUM)
    END-IF.

WATCH-OUT.
    MOVE C-PNUM(CX) TO PNUM
    IF PNUM > 1
        MOVE SOCK TO SV-FD
        MOVE POLLOUT TO SV-EV
        MOVE ZERO TO SV-RV
        MOVE SLOT-RAW TO POLL-ITEM(PNUM)
    END-IF.
>>END-IF

HANDLE-HELD-CONN.
    MOVE "N" TO F-HAS-DATA
    SET ADDRESS OF HOLD-AREA TO C-HOLD(CX)
    IF HOLD-OUT-LEN > 0
        MOVE HOLD-OUT-LEN TO OUT-LEN
        MOVE HOLD-OUT-OFF TO OUT-OFF
        PERFORM UNTIL OUT-OFF >= OUT-LEN
            MOVE OUT-LEN TO IO-LEN
            SUBTRACT OUT-OFF FROM IO-LEN
>>IF LINUX DEFINED
            CALL "syscall" USING BY VALUE SYS-SENDTO BY VALUE SOCK
                BY REFERENCE HOLD-OUT(OUT-OFF + 1:) BY VALUE IO-LEN
                BY VALUE MSG-NOSIGNAL BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
>>ELSE
            CALL "send" USING BY VALUE SOCK BY REFERENCE HOLD-OUT(OUT-OFF + 1:)
                BY VALUE IO-LEN BY VALUE 0 RETURNING CALL-RESULT
>>END-IF
            EVALUATE TRUE
                WHEN CALL-INT > 0
                    ADD CALL-INT TO OUT-OFF
                WHEN CALL-INT < 0 AND SYS-ERRNO = E-INTR
                    CONTINUE
                WHEN CALL-INT = 0 OR (CALL-INT < 0 AND SYS-ERRNO = E-AGAIN)
                    MOVE OUT-OFF TO HOLD-OUT-OFF
                    EXIT PARAGRAPH
                WHEN OTHER
                    PERFORM CLOSE-CONNECTION
                    EXIT PARAGRAPH
            END-EVALUATE
        END-PERFORM
        MOVE ZERO TO HOLD-OUT-LEN HOLD-OUT-OFF
        IF HOLD-CLOSING = "Y"
            PERFORM CLOSE-CONNECTION
            EXIT PARAGRAPH
        END-IF
        PERFORM WATCH-IN
        IF HOLD-IN-LEN > 0
            MOVE HOLD-IN-LEN TO RLEN
            MOVE HOLD-IN(1:RLEN) TO RBUF(1:RLEN)
            MOVE RLEN TO RLEN-END
            ADD 1 TO RLEN-END
            MOVE LF-CHAR TO RBUF(RLEN-END:1)
            MOVE ZERO TO HOLD-IN-LEN
            MOVE C-ONE TO RPOS
            MOVE "Y" TO F-HAS-DATA
        END-IF
        EXIT PARAGRAPH
    END-IF
    MOVE HOLD-IN-LEN TO RLEN
    IF RLEN = 0
>>IF LINUX DEFINED
        CALL "syscall" USING BY VALUE SYS-RECVFROM BY VALUE SOCK
            BY REFERENCE RBUF BY VALUE RBUF-CAP
            BY VALUE 0 BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
>>ELSE
        CALL "recv" USING BY VALUE SOCK BY REFERENCE RBUF
            BY VALUE RBUF-CAP BY VALUE 0 RETURNING CALL-RESULT
>>END-IF
    ELSE
        MOVE HOLD-IN(1:RLEN) TO RBUF(1:RLEN)
        MOVE C-RBUF-CAP TO IO-LEN
        SUBTRACT RLEN FROM IO-LEN
        IF IO-LEN <= 0
            PERFORM REJECT-IMMEDIATE
            EXIT PARAGRAPH
        END-IF
>>IF LINUX DEFINED
        CALL "syscall" USING BY VALUE SYS-RECVFROM BY VALUE SOCK
            BY REFERENCE RBUF(RLEN + 1:) BY VALUE IO-LEN
            BY VALUE 0 BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
>>ELSE
        CALL "recv" USING BY VALUE SOCK BY REFERENCE RBUF(RLEN + 1:)
            BY VALUE IO-LEN BY VALUE 0 RETURNING CALL-RESULT
>>END-IF
    END-IF
    IF CALL-INT <= 0
        IF CALL-INT < 0 AND (SYS-ERRNO = E-AGAIN OR SYS-ERRNO = E-INTR)
            EXIT PARAGRAPH
        END-IF
        PERFORM CLOSE-CONNECTION
        EXIT PARAGRAPH
    END-IF
    ADD CALL-INT TO RLEN
    MOVE RLEN TO RLEN-END
    ADD 1 TO RLEN-END
    MOVE LF-CHAR TO RBUF(RLEN-END:1)
    IF HOLD-IN-LEN NOT = 0
        MOVE ZERO TO HOLD-IN-LEN
    END-IF
    MOVE C-ONE TO RPOS
    MOVE "Y" TO F-HAS-DATA.

FINISH-CONN-SLOW.
    IF DEAD = "Y"
        PERFORM CLOSE-CONNECTION
        EXIT PARAGRAPH
    END-IF
    IF CLOSE-AFTER = "N" AND RPOS <= RLEN
        MOVE RLEN TO KEEP-LEN
        SUBTRACT RPOS FROM KEEP-LEN
        ADD 1 TO KEEP-LEN
        PERFORM ENSURE-HOLD
        MOVE RBUF(RPOS:KEEP-LEN) TO HOLD-IN(1:KEEP-LEN)
        MOVE KEEP-LEN TO HOLD-IN-LEN
    END-IF
    IF BLOCKED = "N" AND WLEN > 0
        PERFORM SEND-WBUF
    END-IF
    EVALUATE TRUE
        WHEN DEAD = "Y"
            PERFORM CLOSE-CONNECTION
        WHEN CLOSE-AFTER = "Y" AND BLOCKED = "Y"
            SET ADDRESS OF HOLD-AREA TO C-HOLD(CX)
            MOVE "Y" TO HOLD-CLOSING
        WHEN CLOSE-AFTER = "Y"
            PERFORM CLOSE-CONNECTION
    END-EVALUATE.

REJECT-IMMEDIATE.
    MOVE ZERO TO WLEN
    PERFORM BUILD-400-WBUF
    MOVE "N" TO BLOCKED DEAD
    PERFORM SEND-WBUF
    IF BLOCKED = "Y" AND DEAD = "N"
        SET ADDRESS OF HOLD-AREA TO C-HOLD(CX)
        MOVE "Y" TO HOLD-CLOSING
    ELSE
        PERFORM CLOSE-CONNECTION
    END-IF.

FINISH-SEND-WBUF.
    MOVE ZERO TO SENT
    IF CALL-INT > 0
        MOVE CALL-INT TO SENT
    ELSE
        IF CALL-INT < 0 AND SYS-ERRNO = E-INTR
            CONTINUE
        ELSE
            IF CALL-INT = 0 OR (CALL-INT < 0 AND SYS-ERRNO = E-AGAIN)
                PERFORM HOLD-WBUF
                EXIT PARAGRAPH
            ELSE
                MOVE "Y" TO DEAD
                EXIT PARAGRAPH
            END-IF
        END-IF
    END-IF
    PERFORM UNTIL SENT >= WLEN
        MOVE WLEN TO IO-LEN
        SUBTRACT SENT FROM IO-LEN
>>IF LINUX DEFINED
        CALL "syscall" USING BY VALUE SYS-SENDTO BY VALUE SOCK
            BY REFERENCE WBUF(SENT + 1:) BY VALUE IO-LEN
            BY VALUE MSG-NOSIGNAL BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
>>ELSE
        CALL "send" USING BY VALUE SOCK BY REFERENCE WBUF(SENT + 1:)
            BY VALUE IO-LEN BY VALUE 0 RETURNING CALL-RESULT
>>END-IF
        EVALUATE TRUE
            WHEN CALL-INT > 0
                ADD CALL-INT TO SENT
            WHEN CALL-INT < 0 AND SYS-ERRNO = E-INTR
                CONTINUE
            WHEN CALL-INT = 0 OR (CALL-INT < 0 AND SYS-ERRNO = E-AGAIN)
                PERFORM HOLD-WBUF
                EXIT PERFORM
            WHEN OTHER
                MOVE "Y" TO DEAD
                EXIT PERFORM
        END-EVALUATE
    END-PERFORM.

SEND-WBUF.
    MOVE ZERO TO SENT
    PERFORM UNTIL SENT >= WLEN
        MOVE WLEN TO IO-LEN
        SUBTRACT SENT FROM IO-LEN
>>IF LINUX DEFINED
        CALL "syscall" USING BY VALUE SYS-SENDTO BY VALUE SOCK
            BY REFERENCE WBUF(SENT + 1:) BY VALUE IO-LEN
            BY VALUE MSG-NOSIGNAL BY VALUE 0 BY VALUE 0 RETURNING CALL-RESULT
>>ELSE
        CALL "send" USING BY VALUE SOCK BY REFERENCE WBUF(SENT + 1:)
            BY VALUE IO-LEN BY VALUE 0 RETURNING CALL-RESULT
>>END-IF
        EVALUATE TRUE
            WHEN CALL-INT > 0
                ADD CALL-INT TO SENT
            WHEN CALL-INT < 0 AND SYS-ERRNO = E-INTR
                CONTINUE
            WHEN CALL-INT = 0 OR (CALL-INT < 0 AND SYS-ERRNO = E-AGAIN)
                PERFORM HOLD-WBUF
                EXIT PERFORM
            WHEN OTHER
                MOVE "Y" TO DEAD
                EXIT PERFORM
        END-EVALUATE
    END-PERFORM
    MOVE ZERO TO WLEN.

HOLD-WBUF.
    MOVE WLEN TO KEEP-LEN
    SUBTRACT SENT FROM KEEP-LEN
    PERFORM ENSURE-HOLD
    MOVE WBUF(SENT + 1:KEEP-LEN) TO HOLD-OUT(1:KEEP-LEN)
    MOVE KEEP-LEN TO HOLD-OUT-LEN
    MOVE ZERO TO HOLD-OUT-OFF
    MOVE "Y" TO BLOCKED
    PERFORM WATCH-OUT.

ENSURE-HOLD.
    IF C-HOLD(CX) = NULL
        ALLOCATE HOLD-SIZE CHARACTERS RETURNING C-HOLD(CX)
        SET ADDRESS OF HOLD-AREA TO C-HOLD(CX)
        MOVE ZERO TO HOLD-IN-LEN HOLD-OUT-LEN HOLD-OUT-OFF
        MOVE "N" TO HOLD-CLOSING
    ELSE
        SET ADDRESS OF HOLD-AREA TO C-HOLD(CX)
    END-IF.

CLOSE-CONNECTION.
>>IF LINUX DEFINED
    CALL "syscall" USING BY VALUE SYS-CLOSE BY VALUE SOCK RETURNING CALL-RESULT
>>ELSE
    CALL "close" USING BY VALUE SOCK RETURNING CALL-RESULT
>>END-IF
    IF C-HOLD(CX) NOT = NULL
        FREE C-HOLD(CX)
        SET C-HOLD(CX) TO NULL
    END-IF
>>IF LINUX DEFINED
    MOVE "Y" TO SOCK-IN-EP
>>ELSE
    MOVE C-PNUM(CX) TO PNUM
    IF PNUM > 1 AND PNUM <= ACT-COUNT
        IF PNUM < ACT-COUNT
            MOVE POLL-ITEM(ACT-COUNT) TO SLOT-RAW
            MOVE SLOT-RAW TO POLL-ITEM(PNUM)
            MOVE SV-FD TO SWAP-FD
            MOVE SWAP-FD TO SWAP-CX
            ADD 1 TO SWAP-CX
            MOVE PNUM TO C-PNUM(SWAP-CX)
        END-IF
        SUBTRACT 1 FROM ACT-COUNT
    END-IF
    MOVE ZERO TO C-PNUM(CX)
>>END-IF
    .

*> -- Cold HTTP / HTCPCP fallback helpers ----------------------------------
CHECK-HEAD-LIMIT.
    MOVE "I" TO F-STATE
    MOVE RLEN TO REM-LEN
    SUBTRACT RPOS FROM REM-LEN
    ADD 1 TO REM-LEN
    IF REM-LEN > SLICE-CAP
        MOVE "B" TO F-STATE
    END-IF.

SKIP-HEADER-LINE-COLD.
    PERFORM UNTIL RBUF(P:1) = X"0A" OR RBUF(P + 1:1) = X"0A"
                  OR RBUF(P + 2:1) = X"0A" OR RBUF(P + 3:1) = X"0A"
                  OR RBUF(P + 4:1) = X"0A" OR RBUF(P + 5:1) = X"0A"
                  OR RBUF(P + 6:1) = X"0A" OR RBUF(P + 7:1) = X"0A"
        ADD 8 TO P
    END-PERFORM
    PERFORM UNTIL RBUF(P:1) = X"0A"
        ADD 1 TO P
    END-PERFORM
    ADD 1 TO P.

PARSE-HEADER-CI.
    MOVE P TO Q
    PERFORM UNTIL RBUF(Q:1) NOT = " " AND RBUF(Q:1) NOT = X"09"
        ADD 1 TO Q
    END-PERFORM
    MOVE Q TO NAME-START
    PERFORM UNTIL RBUF(Q:1) = ":" OR RBUF(Q:1) = X"0A"
        ADD 1 TO Q
    END-PERFORM
    IF Q > RLEN OR RBUF(Q:1) = X"0A"
        MOVE Q TO P
        ADD 1 TO P
        EXIT PARAGRAPH
    END-IF
    MOVE Q TO NAME-END
    PERFORM UNTIL NAME-END <= NAME-START
        IF RBUF(NAME-END - 1:1) NOT = " " AND RBUF(NAME-END - 1:1) NOT = X"09"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM NAME-END
    END-PERFORM
    MOVE NAME-END TO NAME-LEN
    SUBTRACT NAME-START FROM NAME-LEN
    MOVE Q TO P
    ADD 1 TO P
    IF NAME-LEN = 12 OR NAME-LEN = 14 OR NAME-LEN = 16 OR NAME-LEN = 10
        MOVE RBUF(NAME-START:NAME-LEN) TO NAME-BUF(1:NAME-LEN)
        PERFORM VARYING I FROM C-ONE BY 1 UNTIL I > NAME-LEN
            MOVE NAME-BUF(I:1) TO CH-X
            IF CH-N >= 65 AND CH-N <= 90
                ADD 32 TO CH-N
                MOVE CH-X TO NAME-BUF(I:1)
            END-IF
        END-PERFORM
        EVALUATE NAME-LEN
            WHEN 12
                IF NAME-BUF(1:12) = "content-type"
                    PERFORM TAKE-CONTENT-TYPE-SLOW
                    EXIT PARAGRAPH
                END-IF
            WHEN 14
                IF NAME-BUF(1:14) = "content-length"
                    PERFORM PARSE-CL-VAL-SLOW
                    EXIT PARAGRAPH
                END-IF
            WHEN 16
                IF NAME-BUF(1:16) = "accept-additions"
                    PERFORM PARSE-AA-LINE-COLD
                    EXIT PARAGRAPH
                END-IF
            WHEN 10
                IF NAME-BUF(1:10) = "connection"
                    PERFORM PARSE-CONN-VAL
                    EXIT PARAGRAPH
                END-IF
        END-EVALUATE
    END-IF
    PERFORM SKIP-HEADER-LINE-COLD.

TAKE-CONTENT-TYPE-SLOW.
    PERFORM UNTIL RBUF(P:1) NOT = " " AND RBUF(P:1) NOT = X"09"
        ADD 1 TO P
    END-PERFORM
    MOVE P TO VAL-AT
    MOVE P TO Q
    PERFORM UNTIL RBUF(Q:1) = X"0A"
        ADD 1 TO Q
    END-PERFORM
    IF Q > RLEN
        MOVE Q TO P
        ADD 1 TO P
        EXIT PARAGRAPH
    END-IF
    MOVE Q TO VAL-END
    MOVE Q TO P
    ADD 1 TO P
    PERFORM UNTIL VAL-END <= VAL-AT
        IF RBUF(VAL-END - 1:1) NOT = " "
           AND RBUF(VAL-END - 1:1) NOT = X"09"
           AND RBUF(VAL-END - 1:1) NOT = X"0D"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM VAL-END
    END-PERFORM
    MOVE VAL-END TO VAL-LEN
    SUBTRACT VAL-AT FROM VAL-LEN
    MOVE "N" TO F-CT-OK
    IF VAL-LEN = 17
        IF RBUF(VAL-AT:17) = "message/coffeepot"
            MOVE "Y" TO F-CT-OK
        END-IF
    ELSE
        IF VAL-LEN = 30
            IF RBUF(VAL-AT:30) = "application/coffee-pot-command"
                MOVE "Y" TO F-CT-OK
            END-IF
        END-IF
    END-IF.

PARSE-CL-VAL-SLOW.
    PERFORM UNTIL RBUF(P:1) NOT = " " AND RBUF(P:1) NOT = X"09"
        ADD 1 TO P
    END-PERFORM
    MOVE P TO VAL-AT
    MOVE P TO Q
    PERFORM UNTIL RBUF(Q:1) = X"0A"
        ADD 1 TO Q
    END-PERFORM
    IF Q > RLEN
        MOVE Q TO P
        ADD 1 TO P
        EXIT PARAGRAPH
    END-IF
    MOVE Q TO VAL-END
    MOVE Q TO P
    ADD 1 TO P
    PERFORM UNTIL VAL-END <= VAL-AT
        IF RBUF(VAL-END - 1:1) NOT = " "
           AND RBUF(VAL-END - 1:1) NOT = X"09"
           AND RBUF(VAL-END - 1:1) NOT = X"0D"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM VAL-END
    END-PERFORM
    IF VAL-END <= VAL-AT
        MOVE "Y" TO F-BAD-CL
        EXIT PARAGRAPH
    END-IF
    MOVE ZERO TO NUM-VAL
    PERFORM VARYING I FROM VAL-AT BY 1 UNTIL I >= VAL-END
        MOVE RBUF(I:1) TO CH-X
        IF CH-X < "0" OR CH-X > "9"
            MOVE "Y" TO F-BAD-CL
            EXIT PARAGRAPH
        END-IF
        MOVE ZERO TO DIG
        ADD CH-N TO DIG
        SUBTRACT 48 FROM DIG
        MOVE NUM-VAL TO NUM-TMP
        ADD NUM-TMP TO NUM-TMP
        ADD NUM-TMP TO NUM-TMP
        ADD NUM-VAL TO NUM-TMP
        ADD NUM-TMP TO NUM-TMP
        MOVE NUM-TMP TO NUM-VAL
        ADD DIG TO NUM-VAL
        IF NUM-VAL > SLICE-CAP
            MOVE "Y" TO F-BAD-CL
            EXIT PARAGRAPH
        END-IF
    END-PERFORM
    IF F-CLEN >= 0 AND F-CLEN NOT = NUM-VAL
        MOVE "Y" TO F-BAD-CL
        EXIT PARAGRAPH
    END-IF
    MOVE NUM-VAL TO F-CLEN.

PARSE-CONN-VAL.
    PERFORM UNTIL RBUF(P:1) NOT = " " AND RBUF(P:1) NOT = X"09"
        ADD 1 TO P
    END-PERFORM
    MOVE P TO VAL-AT
    MOVE P TO Q
    PERFORM UNTIL RBUF(Q:1) = X"0A"
        ADD 1 TO Q
    END-PERFORM
    IF Q > RLEN
        MOVE Q TO P
        ADD 1 TO P
        EXIT PARAGRAPH
    END-IF
    MOVE Q TO VAL-END
    MOVE Q TO P
    ADD 1 TO P
    PERFORM UNTIL VAL-END <= VAL-AT
        IF RBUF(VAL-END - 1:1) NOT = " "
           AND RBUF(VAL-END - 1:1) NOT = X"09"
           AND RBUF(VAL-END - 1:1) NOT = X"0D"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM VAL-END
    END-PERFORM
    MOVE VAL-END TO CONN-VLEN
    SUBTRACT VAL-AT FROM CONN-VLEN
    IF CONN-VLEN <= 0
        EXIT PARAGRAPH
    END-IF
    IF CONN-VLEN > 64
        MOVE 64 TO CONN-VLEN
    END-IF
    MOVE SPACES TO CONN-BUF-V
    MOVE RBUF(VAL-AT:CONN-VLEN) TO CONN-BUF-V(1:CONN-VLEN)
    INSPECT CONN-BUF-V CONVERTING UPPER-LETTERS TO LOWER-LETTERS
    MOVE ZERO TO TALLY-N
    INSPECT CONN-BUF-V TALLYING TALLY-N FOR ALL "close"
    IF TALLY-N > 0
        MOVE "Y" TO F-CLOSE
    END-IF
    MOVE ZERO TO TALLY-N
    INSPECT CONN-BUF-V TALLYING TALLY-N FOR ALL "keep-alive"
    IF TALLY-N > 0
        MOVE "Y" TO F-KEEP
    END-IF.

PARSE-AA-LINE-COLD.
    IF F-POT-KIND = "T" OR G-BAD = 1
        PERFORM SKIP-HEADER-LINE-COLD
        EXIT PARAGRAPH
    END-IF
    PERFORM FOREVER
        PERFORM UNTIL RBUF(P:1) NOT = " " AND RBUF(P:1) NOT = X"09" AND RBUF(P:1) NOT = X"0D"
            ADD 1 TO P
        END-PERFORM
        IF RBUF(P:1) = X"0A"
            ADD 1 TO P
            EXIT PARAGRAPH
        END-IF
        IF RBUF(P:1) = ","
            ADD 1 TO P
            EXIT PERFORM CYCLE
        END-IF
        MOVE P TO G-S
        ADD 3 TO G-S
        IF G-S > RLEN-END
            MOVE C-ONE TO G-BAD
            PERFORM SKIP-HEADER-LINE-COLD
            EXIT PARAGRAPH
        END-IF
        MOVE RBUF(P:1) TO G-C0-X
        MOVE RBUF(P + 2:1) TO G-C2-X
        MOVE G-HASH-T0(G-C0-N + 1) TO G-H
        ADD G-HASH-T2(G-C2-N + 1) TO G-H
        MOVE G-HASH-ID(G-H) TO G-ID
        IF G-ID = 0
            MOVE C-ONE TO G-BAD
            PERFORM SKIP-HEADER-LINE-COLD
            EXIT PARAGRAPH
        END-IF
        MOVE G-MLEN(G-ID) TO G-NLEN
        MOVE P TO G-S
        ADD G-NLEN TO G-S
        IF G-S > RLEN-END
            MOVE C-ONE TO G-BAD
            PERFORM SKIP-HEADER-LINE-COLD
            EXIT PARAGRAPH
        END-IF
        IF G-NLEN >= 8
            SUBTRACT 8 FROM G-S
            IF RBUF(P:8) NOT = G-MH8(G-ID) OR RBUF(G-S:8) NOT = G-MT8(G-ID)
                MOVE C-ONE TO G-BAD
            END-IF
        ELSE
            IF G-NLEN >= 4
                SUBTRACT 4 FROM G-S
                IF RBUF(P:4) NOT = G-MH4(G-ID) OR RBUF(G-S:4) NOT = G-MT4(G-ID)
                    MOVE C-ONE TO G-BAD
                END-IF
            ELSE
                IF RBUF(P:2) NOT = "Ru" OR RBUF(P + 2:1) NOT = "m"
                    MOVE C-ONE TO G-BAD
                END-IF
            END-IF
        END-IF
        IF G-BAD = 1
            PERFORM SKIP-HEADER-LINE-COLD
            EXIT PARAGRAPH
        END-IF
        ADD G-NLEN TO P
        PERFORM UNTIL RBUF(P:1) NOT = " " AND RBUF(P:1) NOT = X"09" AND RBUF(P:1) NOT = X"0D"
            ADD 1 TO P
        END-PERFORM
        MOVE C-ONE-MILLION TO G-Q
        IF RBUF(P:1) = ","
            ADD 1 TO P
        ELSE
            IF RBUF(P:1) = ";"
                PERFORM UNTIL RBUF(P:1) NOT = ";"
                    ADD 1 TO P
                    PERFORM UNTIL RBUF(P:1) NOT = " " AND RBUF(P:1) NOT = X"09" AND RBUF(P:1) NOT = X"0D"
                        ADD 1 TO P
                    END-PERFORM
                    PERFORM PARSE-PARAM-GENERAL-LINE
                END-PERFORM
                IF RBUF(P:1) = ","
                    ADD 1 TO P
                END-IF
            ELSE
                IF RBUF(P:1) NOT = X"0A"
                    MOVE C-ONE TO G-BAD
                    PERFORM SKIP-HEADER-LINE-COLD
                    EXIT PARAGRAPH
                END-IF
            END-IF
        END-IF
        IF G-Q > 0 AND G-CNT < MAX-CUP
            ADD 1 TO G-CNT
            MOVE G-ID TO G-CUP-ID(G-CNT)
            MOVE G-Q TO G-CUP-Q(G-CNT)
            IF G-CNT > 1
                ADD 2 TO G-PLEN
            END-IF
            ADD G-NLEN TO G-PLEN
            IF G-ID >= 11
                MOVE C-ONE TO G-ALC
            END-IF
        END-IF
        IF RBUF(P:1) = X"0A"
            ADD 1 TO P
            EXIT PARAGRAPH
        END-IF
    END-PERFORM.

SKIP-TO-PARAM-END-LINE.
    PERFORM UNTIL RBUF(P:1) = "," OR RBUF(P:1) = ";" OR RBUF(P:1) = X"0A"
        ADD 1 TO P
    END-PERFORM.

PARSE-PARAM-GENERAL-LINE.
    MOVE P TO G-PSTART
    PERFORM UNTIL RBUF(P:1) = "=" OR RBUF(P:1) = ";" OR RBUF(P:1) = "," OR RBUF(P:1) = X"0A"
        ADD 1 TO P
    END-PERFORM
    IF RBUF(P:1) NOT = "="
        EXIT PARAGRAPH
    END-IF
    MOVE P TO G-PEND
    PERFORM UNTIL G-PEND <= G-PSTART
        IF RBUF(G-PEND - 1:1) NOT = " "
           AND RBUF(G-PEND - 1:1) NOT = X"09"
           AND RBUF(G-PEND - 1:1) NOT = X"0D"
            EXIT PERFORM
        END-IF
        SUBTRACT 1 FROM G-PEND
    END-PERFORM
    MOVE G-PEND TO G-PKLEN
    SUBTRACT G-PSTART FROM G-PKLEN
    ADD 1 TO P
    IF G-PKLEN = 1 AND (RBUF(G-PSTART:1) = "q" OR RBUF(G-PSTART:1) = "Q")
        PERFORM UNTIL RBUF(P:1) NOT = " " AND RBUF(P:1) NOT = X"09" AND RBUF(P:1) NOT = X"0D"
            ADD 1 TO P
        END-PERFORM
        *> Parse decimal weight in millionths.
        MOVE ZERO TO G-INTV G-FRAC G-ND
        PERFORM UNTIL RBUF(P:1) < "0" OR RBUF(P:1) > "9"
            IF G-INTV < C-ONE-MILLION
                MOVE RBUF(P:1) TO G-DG-X
                MOVE G-INTV TO G-INT-TMP
                ADD G-INT-TMP TO G-INT-TMP
                ADD G-INT-TMP TO G-INT-TMP
                ADD G-INTV TO G-INT-TMP
                ADD G-INT-TMP TO G-INT-TMP
                MOVE G-INT-TMP TO G-INTV
                ADD G-DG-N TO G-INTV
                SUBTRACT 48 FROM G-INTV
            END-IF
            ADD 1 TO P
        END-PERFORM
        IF RBUF(P:1) = "."
            ADD 1 TO P
            PERFORM UNTIL RBUF(P:1) < "0" OR RBUF(P:1) > "9"
                IF G-ND < 6
                    ADD 1 TO G-ND
                    MOVE RBUF(P:1) TO G-DG-X
                    MOVE ZERO TO DIG
                    ADD G-DG-N TO DIG
                    SUBTRACT 48 FROM DIG
                    PERFORM VARYING G-DIG-I FROM C-ONE BY 1 UNTIL G-DIG-I > DIG
                        ADD G-POW10(G-ND) TO G-FRAC
                    END-PERFORM
                END-IF
                ADD 1 TO P
            END-PERFORM
        END-IF
        IF G-INTV = 0
            MOVE G-FRAC TO G-Q
        ELSE
            IF G-INTV < 10
                MOVE G-FRAC TO G-Q
                PERFORM VARYING G-DIG-I FROM C-ONE BY 1 UNTIL G-DIG-I > G-INTV
                    ADD C-ONE-MILLION TO G-Q
                END-PERFORM
            ELSE
                MOVE C-TEN-MILLION TO G-Q
            END-IF
        END-IF
    END-IF
    PERFORM SKIP-TO-PARAM-END-LINE.

WRITE-CL-GENERAL-WBUF.
    MOVE G-PLEN TO G-N
    IF G-N < 10
        MOVE DEC-DIGITS(G-N + 1:1) TO WBUF(WLEN + 1:1)
        ADD 1 TO WLEN
    ELSE
        IF G-N < 100
            MOVE DEC-PAIR(G-N + 1) TO WBUF(WLEN + 1:2)
            ADD 2 TO WLEN
        ELSE
            MOVE ZERO TO G-D1000 G-D100
            PERFORM UNTIL G-N < 1000
                SUBTRACT 1000 FROM G-N
                ADD 1 TO G-D1000
            END-PERFORM
            PERFORM UNTIL G-N < 100
                SUBTRACT 100 FROM G-N
                ADD 1 TO G-D100
            END-PERFORM
            IF G-PLEN >= 1000
                MOVE DEC-DIGITS(G-D1000 + 1:1) TO WBUF(WLEN + 1:1)
                ADD 1 TO WLEN
            END-IF
            MOVE DEC-DIGITS(G-D100 + 1:1) TO WBUF(WLEN + 1:1)
            MOVE DEC-PAIR(G-N + 1) TO WBUF(WLEN + 2:2)
            ADD 3 TO WLEN
        END-IF
    END-IF.

BUILD-400-WBUF.
    MOVE HDR-400 TO WBUF(WLEN + 1:80)
    ADD 68 TO WLEN
    MOVE C-ELEVEN TO G-PLEN
    MOVE DEC-PAIR(G-PLEN + 1) TO WBUF(WLEN + 1:2)
    ADD 2 TO WLEN
    MOVE HDR-END TO WBUF(WLEN + 1:4)
    ADD 4 TO WLEN
    MOVE BODY-BAD-REQ TO WBUF(WLEN + 1:11)
    ADD 11 TO WLEN.

BUILD-200-MANY-WBUF.
    *> Stable descending insertion sort for 5..16 poured additions.
    PERFORM VARYING G-SORT-I FROM C-TWO BY 1 UNTIL G-SORT-I > G-CNT
        MOVE G-CUP-ID(G-SORT-I) TO G-KEY-ID
        MOVE G-CUP-Q(G-SORT-I) TO G-KEY-Q
        MOVE G-SORT-I TO G-SORT-J
        SUBTRACT 1 FROM G-SORT-J
        PERFORM UNTIL G-SORT-J < 1
            IF G-CUP-Q(G-SORT-J) >= G-KEY-Q
                EXIT PERFORM
            END-IF
            MOVE G-CUP-ID(G-SORT-J) TO G-CUP-ID(G-SORT-J + 1)
            MOVE G-CUP-Q(G-SORT-J) TO G-CUP-Q(G-SORT-J + 1)
            SUBTRACT 1 FROM G-SORT-J
        END-PERFORM
        MOVE G-KEY-ID TO G-CUP-ID(G-SORT-J + 1)
        MOVE G-KEY-Q TO G-CUP-Q(G-SORT-J + 1)
    END-PERFORM
    IF G-ALC = 1
        MOVE HDR-200-NO TO WBUF(WLEN + 1:80)
        ADD 69 TO WLEN
    ELSE
        MOVE HDR-200-AWAKE TO WBUF(WLEN + 1:80)
        ADD 80 TO WLEN
    END-IF
    PERFORM WRITE-CL-GENERAL-WBUF
    MOVE HDR-END TO WBUF(WLEN + 1:4)
    ADD 4 TO WLEN
    PERFORM VARYING G-SORT-I FROM C-ONE BY 1 UNTIL G-SORT-I > G-CNT
        IF G-SORT-I > 1
            MOVE COMMA-SP TO WBUF(WLEN + 1:2)
            ADD 2 TO WLEN
        END-IF
        MOVE G-CUP-ID(G-SORT-I) TO G-ID
        MOVE G-MPAD(G-ID) TO WBUF(WLEN + 1:16)
        ADD G-MLEN(G-ID) TO WLEN
    END-PERFORM.

END PROGRAM server.

>>IF LINUX DEFINED
IDENTIFICATION DIVISION.
PROGRAM-ID. cafecito_on_term.
DATA DIVISION.
WORKING-STORAGE SECTION.
01 STOP-FLAG           PIC X EXTERNAL.
PROCEDURE DIVISION.
    MOVE "Y" TO STOP-FLAG
    GOBACK.
END PROGRAM cafecito_on_term.
>>END-IF
