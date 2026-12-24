*> dataset.cpy - the dataset, loaded once before the workers start into records,
*> and the shapes /json/{count} writes them with. EXTERNAL: one copy, by name.
01 DATASET EXTERNAL.
   05 DS-LOADED            PIC X.           *> Y when every item fit the records
   05 DS-ITEM-COUNT        BINARY-LONG.
   05 DS-WANT              BINARY-LONG.     *> a request's count: items written
   05 DS-ITEM OCCURS 64.
      10 DI-ID             BINARY-LONG.
      10 DI-NAME           PIC X(64).
      10 DI-NAME-LEN       BINARY-LONG.
      10 DI-NAME-MARK      PIC X.           *> P: nothing to escape, as parsed
      10 DI-CATEGORY       PIC X(64).
      10 DI-CATEGORY-LEN   BINARY-LONG.
      10 DI-CATEGORY-MARK  PIC X.
      10 DI-PRICE          BINARY-LONG.
      10 DI-QUANTITY       BINARY-LONG.
      10 DI-ACTIVE         PIC X.           *> Y: true
      10 DI-TAG-COUNT      BINARY-LONG.
      10 DI-TAG OCCURS 8.
         15 DI-TAG-TEXT    PIC X(32).
         15 DI-TAG-LEN     BINARY-LONG.
         15 DI-TAG-MARK    PIC X.
      10 DI-SCORE          BINARY-LONG.
      10 DI-RATING-COUNT   BINARY-LONG.
      10 DI-TOTAL          BINARY-DOUBLE.   *> price x quantity x m, set per request
*> {"items": [the first DS-WANT items], "count": DS-WANT}
01 RESPONSE-SHAPE EXTERNAL.
   COPY "nec-json-shape.cpy".
01 ITEM-SHAPE EXTERNAL.
   COPY "nec-json-shape.cpy".
