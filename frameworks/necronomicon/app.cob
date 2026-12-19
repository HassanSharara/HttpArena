>>SOURCE FORMAT FREE
*> HttpArena's HTTP/1.1 profiles, on Necronomicon: the routes, and a handler for
*> each. The framework does the rest - workers, connections, HTTP/1.1, routing,
*> parameters, TLS, gzip, timers, JSON.
IDENTIFICATION DIVISION.
PROGRAM-ID. arena.
DATA DIVISION.
WORKING-STORAGE SECTION.
01 TLS-PORT                BINARY-LONG VALUE 8081.
01 GZIP-LEVEL              BINARY-LONG VALUE 2.
01 CERT-PATH               PIC X(18) VALUE Z"/certs/server.crt".
01 DATA-PATH               PIC X(19) VALUE Z"/data/dataset.json".
01 READABLE                BINARY-LONG.
01 CALL-RESULT             USAGE POINTER.
01 CALL-RESULT-PARTS REDEFINES CALL-RESULT.
   05 RESULT               BINARY-LONG.
   05 FILLER               BINARY-LONG.
01 DATA-FD                 BINARY-LONG.
01 TEXT-PTR                USAGE POINTER.
01 TEXT-LEN                BINARY-LONG.
01 TEXT-ROOM               BINARY-LONG.
01 ITEM-I                  BINARY-LONG.
01 TAG-I                   BINARY-LONG.
01 ITEM-NODE               BINARY-LONG.
01 ROOT-NODE               BINARY-LONG.
01 OBJ-NODE                BINARY-LONG.
01 TAGS-NODE               BINARY-LONG.
01 FOUND-NODE              BINARY-LONG.
01 KEY-TEXT                PIC X(16).
01 KEY-LEN                 BINARY-LONG.
01 INT-VALUE               BINARY-LONG.
01 TEXT-VALUE              PIC X(64).
01 TEXT-VALUE-LEN          BINARY-LONG.
01 TEXT-VALUE-MARK         PIC X.
01 TEXT-MAX                BINARY-LONG.
01 FITS                    PIC X.
01 BAD-ITEM                PIC Z9.
01 DATASET-DOC.
   COPY "nec-json.cpy".
COPY "dataset.cpy".
LINKAGE SECTION.
01 TEXT-BYTES              PIC X(1048576).
COPY "nec-json-nodes.cpy".
PROCEDURE DIVISION.
    CALL "nec-route" USING "GET"  "/baseline11?a&b" "baseline"
    CALL "nec-route" USING "POST" "/baseline11?a&b" "baseline"
    CALL "nec-route" USING "GET"  "/delay/{ms}"     "delay"
    CALL "nec-route" USING "POST" "/echo"           "echo"
    CALL "nec-route" USING "GET"  "/json/{count}?m" "dataset-json"
    CALL "nec-route" USING "POST" "/json?k"         "reorder-json"
    CALL "nec-gzip" USING GZIP-LEVEL
    PERFORM LOAD-DATASET
    PERFORM BUILD-SHAPES
    *> TLS on 8081 when the harness mounts a certificate
    CALL "access" USING BY REFERENCE CERT-PATH BY VALUE 4 RETURNING READABLE
    IF READABLE = 0
        CALL "nec-listen-tls" USING TLS-PORT "/certs/server.crt" "/certs/server.key"
    END-IF
    CALL "nec-run"
    STOP RUN.

LOAD-DATASET.
    *> /data/dataset.json, read and parsed once, before the workers start, then
    *> its first 64 items copied into the DATASET records: an item that does not
    *> fit them leaves the dataset unloaded, and /json/{count} answers 500
    MOVE "N" TO DS-LOADED
    MOVE ZERO TO DS-ITEM-COUNT
    CALL "open" USING BY REFERENCE DATA-PATH BY VALUE 0 RETURNING CALL-RESULT
    MOVE RESULT TO DATA-FD
    IF DATA-FD < 0
        DISPLAY "arena: no /data/dataset.json; /json/{count} answers 500" UPON SYSERR
        EXIT PARAGRAPH
    END-IF
    MOVE 1048576 TO TEXT-ROOM
    CALL "malloc" USING BY VALUE TEXT-ROOM RETURNING CALL-RESULT
    SET TEXT-PTR TO CALL-RESULT
    SET ADDRESS OF TEXT-BYTES TO TEXT-PTR
    MOVE ZERO TO TEXT-LEN
    PERFORM FOREVER
        COMPUTE TEXT-ROOM = 1048576 - TEXT-LEN
        CALL "read" USING BY VALUE DATA-FD BY REFERENCE TEXT-BYTES(TEXT-LEN + 1:)
            BY VALUE TEXT-ROOM RETURNING CALL-RESULT
        IF RESULT <= 0
            EXIT PERFORM
        END-IF
        ADD RESULT TO TEXT-LEN
    END-PERFORM
    CALL "close" USING BY VALUE DATA-FD RETURNING CALL-RESULT
    CALL "nec-json-parse" USING DATASET-DOC TEXT-BYTES TEXT-LEN
    CALL "free" USING BY VALUE TEXT-PTR
    MOVE NJ-ROOT OF DATASET-DOC TO ROOT-NODE
    SET ADDRESS OF NJ-NODES TO NJ-NODES-PTR OF DATASET-DOC
    SET ADDRESS OF NJ-SLOTS TO NJ-SLOTS-PTR OF DATASET-DOC
    SET ADDRESS OF NJ-BYTES TO NJ-BYTES-PTR OF DATASET-DOC
    IF NJ-ERROR OF DATASET-DOC NOT = 0 OR ROOT-NODE = 0 OR NOT NJ-ARRAY(ROOT-NODE)
        DISPLAY "arena: /data/dataset.json is not a JSON array" UPON SYSERR
        EXIT PARAGRAPH
    END-IF
    MOVE NJ-LEN(ROOT-NODE) TO DS-ITEM-COUNT
    IF DS-ITEM-COUNT > 64
        MOVE 64 TO DS-ITEM-COUNT
    END-IF
    MOVE "Y" TO FITS
    PERFORM VARYING ITEM-I FROM 1 BY 1 UNTIL ITEM-I > DS-ITEM-COUNT OR FITS = "N"
        MOVE NJ-SLOT(NJ-AT(ROOT-NODE) + ITEM-I - 1) TO ITEM-NODE
        PERFORM LOAD-ITEM
        MOVE ITEM-I TO BAD-ITEM
    END-PERFORM
    CALL "nec-json-free" USING DATASET-DOC
    IF FITS = "N"
        DISPLAY "arena: item " BAD-ITEM " of /data/dataset.json does not fit; "
            "/json/{count} answers 500" UPON SYSERR
        EXIT PARAGRAPH
    END-IF
    MOVE "Y" TO DS-LOADED.

LOAD-ITEM.
    *> one item into DS-ITEM(ITEM-I): FITS = N when it does not go
    IF NOT NJ-OBJECT(ITEM-NODE)
        MOVE "N" TO FITS
        EXIT PARAGRAPH
    END-IF
    MOVE ITEM-NODE TO OBJ-NODE
    MOVE "id" TO KEY-TEXT
    MOVE 2 TO KEY-LEN
    PERFORM FIND-INT
    MOVE INT-VALUE TO DI-ID(ITEM-I)
    MOVE "name" TO KEY-TEXT
    MOVE 4 TO KEY-LEN
    MOVE 64 TO TEXT-MAX
    PERFORM FIND-TEXT
    MOVE TEXT-VALUE TO DI-NAME(ITEM-I)
    MOVE TEXT-VALUE-LEN TO DI-NAME-LEN(ITEM-I)
    MOVE TEXT-VALUE-MARK TO DI-NAME-MARK(ITEM-I)
    MOVE "category" TO KEY-TEXT
    MOVE 8 TO KEY-LEN
    PERFORM FIND-TEXT
    MOVE TEXT-VALUE TO DI-CATEGORY(ITEM-I)
    MOVE TEXT-VALUE-LEN TO DI-CATEGORY-LEN(ITEM-I)
    MOVE TEXT-VALUE-MARK TO DI-CATEGORY-MARK(ITEM-I)
    MOVE "price" TO KEY-TEXT
    MOVE 5 TO KEY-LEN
    PERFORM FIND-INT
    MOVE INT-VALUE TO DI-PRICE(ITEM-I)
    MOVE "quantity" TO KEY-TEXT
    MOVE 8 TO KEY-LEN
    PERFORM FIND-INT
    MOVE INT-VALUE TO DI-QUANTITY(ITEM-I)
    MOVE "active" TO KEY-TEXT
    MOVE 6 TO KEY-LEN
    PERFORM FIND-MEMBER
    EVALUATE TRUE
        WHEN FOUND-NODE = 0
            MOVE "N" TO FITS
        WHEN NJ-TRUE(FOUND-NODE)
            MOVE "Y" TO DI-ACTIVE(ITEM-I)
        WHEN NJ-FALSE(FOUND-NODE)
            MOVE "N" TO DI-ACTIVE(ITEM-I)
        WHEN OTHER
            MOVE "N" TO FITS
    END-EVALUATE
    MOVE "tags" TO KEY-TEXT
    MOVE 4 TO KEY-LEN
    PERFORM FIND-MEMBER
    IF FOUND-NODE = 0
        MOVE "N" TO FITS
    ELSE
        IF NOT NJ-ARRAY(FOUND-NODE) OR NJ-LEN(FOUND-NODE) > 8
            MOVE "N" TO FITS
        ELSE
            MOVE NJ-LEN(FOUND-NODE) TO DI-TAG-COUNT(ITEM-I)
            MOVE FOUND-NODE TO TAGS-NODE
            MOVE 32 TO TEXT-MAX
            PERFORM VARYING TAG-I FROM 1 BY 1 UNTIL TAG-I > DI-TAG-COUNT(ITEM-I)
                MOVE NJ-SLOT(NJ-AT(TAGS-NODE) + TAG-I - 1) TO FOUND-NODE
                PERFORM TAKE-TEXT
                MOVE TEXT-VALUE TO DI-TAG-TEXT(ITEM-I, TAG-I)
                MOVE TEXT-VALUE-LEN TO DI-TAG-LEN(ITEM-I, TAG-I)
                MOVE TEXT-VALUE-MARK TO DI-TAG-MARK(ITEM-I, TAG-I)
            END-PERFORM
        END-IF
    END-IF
    MOVE "rating" TO KEY-TEXT
    MOVE 6 TO KEY-LEN
    PERFORM FIND-MEMBER
    IF FOUND-NODE = 0
        MOVE "N" TO FITS
        EXIT PARAGRAPH
    END-IF
    IF NOT NJ-OBJECT(FOUND-NODE)
        MOVE "N" TO FITS
        EXIT PARAGRAPH
    END-IF
    MOVE FOUND-NODE TO OBJ-NODE
    MOVE "score" TO KEY-TEXT
    MOVE 5 TO KEY-LEN
    PERFORM FIND-INT
    MOVE INT-VALUE TO DI-SCORE(ITEM-I)
    MOVE "count" TO KEY-TEXT
    MOVE 5 TO KEY-LEN
    PERFORM FIND-INT
    MOVE INT-VALUE TO DI-RATING-COUNT(ITEM-I)
    MOVE ZERO TO DI-TOTAL(ITEM-I).

FIND-MEMBER.
    CALL "nec-json-find" USING DATASET-DOC OBJ-NODE KEY-TEXT KEY-LEN FOUND-NODE.

FIND-INT.
    *> OBJ-NODE's member KEY-TEXT: a whole number in 32 bits, into INT-VALUE
    MOVE ZERO TO INT-VALUE
    PERFORM FIND-MEMBER
    IF FOUND-NODE = 0
        MOVE "N" TO FITS
        EXIT PARAGRAPH
    END-IF
    IF NOT NJ-INT(FOUND-NODE)
        MOVE "N" TO FITS
        EXIT PARAGRAPH
    END-IF
    IF NJ-INT-VALUE(FOUND-NODE) < -2147483648 OR NJ-INT-VALUE(FOUND-NODE) > 2147483647
        MOVE "N" TO FITS
        EXIT PARAGRAPH
    END-IF
    MOVE NJ-INT-VALUE(FOUND-NODE) TO INT-VALUE.

FIND-TEXT.
    *> OBJ-NODE's member KEY-TEXT: a string of TEXT-MAX bytes or fewer
    PERFORM FIND-MEMBER
    PERFORM TAKE-TEXT.

TAKE-TEXT.
    *> FOUND-NODE's string, into TEXT-VALUE and TEXT-VALUE-LEN, with the parser's
    *> mark: P when it has nothing JSON escapes
    MOVE SPACES TO TEXT-VALUE
    MOVE ZERO TO TEXT-VALUE-LEN
    MOVE SPACE TO TEXT-VALUE-MARK
    IF FOUND-NODE = 0
        MOVE "N" TO FITS
        EXIT PARAGRAPH
    END-IF
    IF NOT NJ-STRING(FOUND-NODE) OR NJ-LEN(FOUND-NODE) > TEXT-MAX
        MOVE "N" TO FITS
        EXIT PARAGRAPH
    END-IF
    MOVE NJ-LEN(FOUND-NODE) TO TEXT-VALUE-LEN
    MOVE NJ-STR-PLAIN(FOUND-NODE) TO TEXT-VALUE-MARK
    IF TEXT-VALUE-LEN > 0
        MOVE NJ-BYTES(NJ-AT(FOUND-NODE):TEXT-VALUE-LEN) TO TEXT-VALUE
    END-IF.

BUILD-SHAPES.
    *> how the records are written: an item, and the response that holds them
    CALL "nec-shape" USING ITEM-SHAPE DS-ITEM(1)
    CALL "nec-shape-int" USING ITEM-SHAPE "id" DI-ID(1)
    CALL "nec-shape-plain-text" USING ITEM-SHAPE "name" DI-NAME(1) DI-NAME-LEN(1)
        DI-NAME-MARK(1)
    CALL "nec-shape-plain-text" USING ITEM-SHAPE "category" DI-CATEGORY(1)
        DI-CATEGORY-LEN(1) DI-CATEGORY-MARK(1)
    CALL "nec-shape-int" USING ITEM-SHAPE "price" DI-PRICE(1)
    CALL "nec-shape-int" USING ITEM-SHAPE "quantity" DI-QUANTITY(1)
    CALL "nec-shape-bool" USING ITEM-SHAPE "active" DI-ACTIVE(1)
    CALL "nec-shape-plain-texts" USING ITEM-SHAPE "tags" DI-TAG(1, 1) DI-TAG-TEXT(1, 1)
        DI-TAG-LEN(1, 1) DI-TAG-MARK(1, 1) DI-TAG-COUNT(1)
    CALL "nec-shape-object" USING ITEM-SHAPE "rating"
    CALL "nec-shape-int" USING ITEM-SHAPE "score" DI-SCORE(1)
    CALL "nec-shape-int" USING ITEM-SHAPE "count" DI-RATING-COUNT(1)
    CALL "nec-shape-end" USING ITEM-SHAPE
    CALL "nec-shape-long" USING ITEM-SHAPE "total" DI-TOTAL(1)
    CALL "nec-shape" USING RESPONSE-SHAPE DATASET
    CALL "nec-shape-records" USING RESPONSE-SHAPE "items" ITEM-SHAPE DS-ITEM(1) DS-WANT
    CALL "nec-shape-int" USING RESPONSE-SHAPE "count" DS-WANT.
END PROGRAM arena.

*> GET and POST /baseline11?a=..&b=..: the sum of a, b and a body's number, in
*> 32 bits (BINARY-LONG arithmetic is plain C in GnuCOBOL; 64-bit is not).
IDENTIFICATION DIVISION.
PROGRAM-ID. baseline.
DATA DIVISION.
WORKING-STORAGE SECTION.
01 TOTAL                   BINARY-LONG.
01 BODY-NUM                BINARY-LONG.
01 BODY-OK                 PIC X.
LINKAGE SECTION.
COPY "necronomicon.cpy".
COPY "nec-views.cpy".
PROCEDURE DIVISION USING NEC-CTX.
    MOVE NEC-ARG-INT(1) TO TOTAL
    ADD NEC-ARG-INT(2) TO TOTAL
    IF NEC-BODY-LEN > 0
        SET ADDRESS OF NEC-BODY-BYTES TO NEC-BODY-PTR
        CALL "nec-to-int" USING NEC-BODY-BYTES NEC-BODY-LEN BODY-NUM BODY-OK
        IF BODY-OK = "Y"
            ADD BODY-NUM TO TOTAL
        END-IF
    END-IF
    SET NEC-TYPE-TEXT TO TRUE
    CALL "nec-write-int" USING NEC-CTX TOTAL
    GOBACK.
END PROGRAM baseline.

*> GET /delay/{ms}: ms, after ms milliseconds. The handler is called again when
*> the time is up, with the number it kept in NEC-STATE.
IDENTIFICATION DIVISION.
PROGRAM-ID. delay.
DATA DIVISION.
WORKING-STORAGE SECTION.
01 STATUS-400              BINARY-SHORT UNSIGNED VALUE 400.
LINKAGE SECTION.
COPY "necronomicon.cpy".
PROCEDURE DIVISION USING NEC-CTX.
    IF NEC-RESUMED
        SET NEC-TYPE-TEXT TO TRUE
        CALL "nec-write-num" USING NEC-CTX NEC-STATE
        GOBACK
    END-IF
    IF NOT NEC-ARG-IS-NUM(1) OR NEC-ARG-NUM(1) < 0
        MOVE STATUS-400 TO NEC-STATUS
        GOBACK
    END-IF
    MOVE NEC-ARG-NUM(1) TO NEC-STATE
    CALL "nec-sleep" USING NEC-CTX NEC-ARG-NUM(1)
    GOBACK.
END PROGRAM delay.

*> POST /echo: the body, as it came.
IDENTIFICATION DIVISION.
PROGRAM-ID. echo.
DATA DIVISION.
LINKAGE SECTION.
COPY "necronomicon.cpy".
COPY "nec-views.cpy".
PROCEDURE DIVISION USING NEC-CTX.
    SET ADDRESS OF NEC-BODY-BYTES TO NEC-BODY-PTR
    SET NEC-TYPE-OCTETS TO TRUE
    CALL "nec-write" USING NEC-CTX NEC-BODY-BYTES NEC-BODY-LEN
    GOBACK.
END PROGRAM echo.

*> GET /json/{count}?m=..: the dataset's first count items, each with its total -
*> price times quantity times m - written by the framework's JSON writer from the
*> dataset's records; gzipped by the framework when the client asks.
IDENTIFICATION DIVISION.
PROGRAM-ID. dataset-json.
DATA DIVISION.
WORKING-STORAGE SECTION.
01 WANT                    BINARY-LONG.
01 I                       BINARY-LONG.
01 STATUS-500              BINARY-SHORT UNSIGNED VALUE 500.
*> GnuCOBOL computes every product - COMPUTE, MULTIPLY - in GMP decimals, some 270
*> instructions each, set up on every call of a program that has one. A product
*> here is libgcc's 128-bit multiply, __multi3, of 64-bit factors with zero high
*> halves: its low half, in one register, is the 64-bit product, signed - exact
*> while it fits in 64 bits (m below about 10 ** 14 here).
01 FACTOR-A                BINARY-DOUBLE.
01 FACTOR-B                BINARY-DOUBLE.
01 M-64                    BINARY-DOUBLE.
01 HIGH-ZERO               BINARY-DOUBLE VALUE 0.
01 PRODUCT                 USAGE POINTER.
01 PRODUCT-N REDEFINES PRODUCT BINARY-DOUBLE.
COPY "dataset.cpy".
LINKAGE SECTION.
COPY "necronomicon.cpy".
PROCEDURE DIVISION USING NEC-CTX.
    IF DS-LOADED NOT = "Y"
        MOVE STATUS-500 TO NEC-STATUS
        GOBACK
    END-IF
    MOVE ZERO TO WANT
    IF NEC-ARG-IS-INT(1) AND NEC-ARG-INT(1) > 0
        MOVE NEC-ARG-INT(1) TO WANT
    END-IF
    IF WANT > DS-ITEM-COUNT
        MOVE DS-ITEM-COUNT TO WANT
    END-IF
    MOVE ZERO TO M-64
    ADD 1 TO M-64
    IF NEC-ARG-IS-NUM(2)
        MOVE NEC-ARG-NUM(2) TO M-64
    END-IF
    PERFORM VARYING I FROM 1 BY 1 UNTIL I > WANT
        *> total = price x quantity x m
        MOVE ZERO TO FACTOR-A FACTOR-B
        ADD DI-PRICE(I) TO FACTOR-A
        ADD DI-QUANTITY(I) TO FACTOR-B
        CALL "__multi3" USING BY VALUE FACTOR-A BY VALUE HIGH-ZERO
            BY VALUE FACTOR-B BY VALUE HIGH-ZERO RETURNING PRODUCT
        CALL "__multi3" USING BY VALUE PRODUCT-N BY VALUE HIGH-ZERO
            BY VALUE M-64 BY VALUE HIGH-ZERO RETURNING PRODUCT
        MOVE PRODUCT-N TO DI-TOTAL(I)
    END-PERFORM
    MOVE WANT TO DS-WANT
    SET NEC-TYPE-JSON TO TRUE
    CALL "nec-json-generate" USING RESPONSE-SHAPE DATASET NEC-OUT
    GOBACK.
END PROGRAM dataset-json.

*> POST /json?k=..: the body parsed into a document, every array in it reversed and
*> turned right by k places, written back. Reversing an array and then turning it
*> right by r = k mod n is reversing its first r elements, and the rest, in place.
IDENTIFICATION DIVISION.
PROGRAM-ID. reorder-json.
DATA DIVISION.
WORKING-STORAGE SECTION.
01 BODY-DOC.
   COPY "nec-json.cpy".
01 K                       BINARY-LONG.
01 NODE-I                  BINARY-LONG.
01 LOW                     BINARY-LONG.
01 HIGH                    BINARY-LONG.
01 SWAP                    BINARY-LONG.
01 STATUS-400              BINARY-SHORT UNSIGNED VALUE 400.
01 CALL-RESULT             USAGE POINTER.     *> div(): the quotient, then the remainder
01 CALL-RESULT-PARTS REDEFINES CALL-RESULT.
   05 QUOTIENT             BINARY-LONG.
   05 R                    BINARY-LONG.
LINKAGE SECTION.
COPY "necronomicon.cpy".
COPY "nec-views.cpy".
COPY "nec-json-nodes.cpy".
PROCEDURE DIVISION USING NEC-CTX.
    SET ADDRESS OF NEC-BODY-BYTES TO NEC-BODY-PTR
    CALL "nec-json-parse" USING BODY-DOC NEC-BODY-BYTES NEC-BODY-LEN
    IF NJ-ERROR OF BODY-DOC NOT = 0
        MOVE STATUS-400 TO NEC-STATUS
        GOBACK
    END-IF
    MOVE ZERO TO K
    IF NEC-ARG-IS-INT(1)
        MOVE NEC-ARG-INT(1) TO K
    END-IF
    IF K < 0 OR (NOT NEC-ARG-ABSENT(1) AND NOT NEC-ARG-IS-INT(1))
        MOVE STATUS-400 TO NEC-STATUS           *> k is a whole number, 0 or more
        GOBACK
    END-IF
    SET ADDRESS OF NJ-NODES TO NJ-NODES-PTR OF BODY-DOC
    SET ADDRESS OF NJ-SLOTS TO NJ-SLOTS-PTR OF BODY-DOC
    PERFORM VARYING NODE-I FROM 1 BY 1 UNTIL NODE-I > NJ-NODE-COUNT OF BODY-DOC
        IF NJ-ARRAY(NODE-I) AND NJ-LEN(NODE-I) > 1
            CALL "div" USING BY VALUE K BY VALUE NJ-LEN(NODE-I) RETURNING CALL-RESULT
            MOVE NJ-AT(NODE-I) TO LOW
            MOVE LOW TO HIGH
            ADD R TO HIGH
            SUBTRACT 1 FROM HIGH
            PERFORM REVERSE-SLOTS
            MOVE NJ-AT(NODE-I) TO LOW
            ADD R TO LOW
            MOVE NJ-AT(NODE-I) TO HIGH
            ADD NJ-LEN(NODE-I) TO HIGH
            SUBTRACT 1 FROM HIGH
            PERFORM REVERSE-SLOTS
        END-IF
    END-PERFORM
    SET NEC-TYPE-JSON TO TRUE
    CALL "nec-json-write" USING BODY-DOC NJ-ROOT OF BODY-DOC NEC-OUT
    GOBACK.

REVERSE-SLOTS.
    PERFORM UNTIL LOW >= HIGH
        MOVE NJ-SLOT(LOW) TO SWAP
        MOVE NJ-SLOT(HIGH) TO NJ-SLOT(LOW)
        MOVE SWAP TO NJ-SLOT(HIGH)
        ADD 1 TO LOW
        SUBTRACT 1 FROM HIGH
    END-PERFORM.
END PROGRAM reorder-json.
