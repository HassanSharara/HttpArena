       >>source format free
identification division.
program-id. siphon.
data division.
working-storage section.
*> This server targets Linux x86-64. File descriptors index the table.
78 max-fd value 16384.
78 max-wire value 8192.
78 cap value 128.
78 nl value x"0d0a".
01 listen-fd binary-long.
01 poll-fd binary-long.
01 conn binary-long.
01 opt binary-long value 1.
01 rc binary-long.
01 last-event binary-long.
01 event-index binary-long.
01 result-fd binary-long.
01 addr4 pic x(16) value x"02001f90000000000000000000000000".
01 send-limit.
   02 seconds-left binary-long-long value 0.
   02 micros binary-long-long value 250000.
01 cpu-mask pic x(128) value low-values.
01 workers binary-long.
01 octet binary-long.
01 bit-no binary-long.
01 bit-value binary-long.
01 count-no binary-long.
01 events-out.
   02 ready-fd occurs 256.
      03 event-flags binary-long.
      03 event-fd binary-long.
      03 filler binary-long.
01 registration.
   02 flags-in binary-long value 1.
   02 fd-in binary-long.
   02 filler binary-long value 0.
01 fragments.
   02 saved-fragment occurs max-fd.
      03 tail-len binary-long.
      03 tail-ptr usage pointer.
01 tail-data pic x(max-wire) based.
01 wire pic x(max-wire).
01 packet pic x(2304).
01 rx-size binary-long.
01 available-room binary-long.
01 frame-start binary-long.
01 next-start binary-long.
01 body-start binary-long.
01 body-size binary-long.
01 header-stop binary-long.
01 posn binary-long.
01 j binary-long.
01 field-end binary-long.
01 first-byte binary-long.
01 field-size binary-long.
01 name-size binary-long.
01 last-byte binary-long.
01 unit-size binary-long.
01 val-start binary-long.
01 scheme-size binary-long.
01 q-factor binary-long.
01 priority-no binary-long.
01 tip binary-long.
01 menu-no binary-long.
01 used binary-long.
01 place-no binary-long.
01 name-ok binary-long.
01 menu-bad binary-long.
01 is-tea binary-long.
01 is-stop binary-long.
01 has-spirit binary-long.
01 got-type binary-long.
01 shut binary-long.
01 done-now binary-long.
01 status-no binary-long.
01 additions.
   02 requested-item occurs cap.
      03 rank-no binary-long.
      03 order-name pic x(13).
      03 order-size binary-long.
01 flavor pic x(13).
01 contents pic x(2048).
01 size-text pic zzz9.
01 tx-pos binary-long.
01 sent-bytes binary-long.
01 remaining binary-long.

procedure division.
main.
    perform choose-workers
    perform varying count-no from 2 by 1 until count-no > workers
        call static "fork" returning rc
        if rc <= 0 exit perform end-if
    end-perform
    perform start-worker
    perform forever
        call static "epoll_wait" using by value poll-fd
            by reference events-out by value 256 -1 returning last-event
        perform varying event-index from 1 by 1 until event-index > last-event
            move event-fd(event-index) to conn
            if conn = listen-fd
                perform admit
            else
                perform service-peer
            end-if
        end-perform
    end-perform.

choose-workers.
    move 0 to workers
    call static "sched_getaffinity" using by value 0 128
        by reference cpu-mask returning rc
    if rc = 0
        perform varying octet from 1 by 1 until octet > 128
            compute bit-value = function ord(cpu-mask(octet:1)) - 1
            perform until bit-value = 0
                divide 2 into bit-value giving bit-value remainder bit-no
                add bit-no to workers
            end-perform
        end-perform
    end-if
    compute workers = function max(1, function min(32, workers)).

start-worker.
    *> AF_INET, SOCK_STREAM | SOCK_NONBLOCK
    call static "socket" using by value 2 2049 0 returning listen-fd
    if listen-fd < 0 perform startup-error end-if
    call static "setsockopt" using by value listen-fd 1 2
        by reference opt by value 4 returning rc
    if rc < 0 perform startup-error end-if
    call static "setsockopt" using by value listen-fd 1 15
        by reference opt by value 4 returning rc
    if rc < 0 perform startup-error end-if
    *> TCP_NODELAY and a bounded send wait are inherited by accepted sockets.
    call static "setsockopt" using by value listen-fd 6 1
        by reference opt by value 4 returning rc
    call static "setsockopt" using by value listen-fd 1 21
        by reference send-limit by value 16 returning rc
    call static "bind" using by value listen-fd
        by reference addr4 by value 16 returning rc
    if rc < 0 perform startup-error end-if
    call static "listen" using by value listen-fd 4096 returning rc
    if rc < 0 perform startup-error end-if
    call static "epoll_create1" using by value 0 returning poll-fd
    if poll-fd < 0 perform startup-error end-if
    move listen-fd to fd-in
    call static "epoll_ctl" using by value poll-fd 1 listen-fd
        by reference registration returning rc
    if rc < 0 perform startup-error end-if.

startup-error.
    display "Unable to start Siphon on port 8080" upon stderr
    stop run returning 1.

admit.
    perform 32 times
        call static "accept" using by value listen-fd 0 0 returning result-fd
        if result-fd < 0 exit perform end-if
        if result-fd > 0 and result-fd <= max-fd
            move result-fd to fd-in
            call static "epoll_ctl" using by value poll-fd 1 result-fd
                by reference registration returning rc
        else
            move -1 to rc
        end-if
        if rc < 0
            call static "close" using by value result-fd returning rc
        end-if
    end-perform.

service-peer.
    *> Only a split request needs retained memory. A complete read is parsed in place.
    move tail-len(conn) to rx-size
    if rx-size > 0
        set address of tail-data to tail-ptr(conn)
        move tail-data(1:rx-size) to wire(1:rx-size)
        free tail-ptr(conn)
        move 0 to tail-len(conn)
    end-if
    compute available-room = max-wire - rx-size
    call static "recv" using by value conn
        by reference wire(rx-size + 1:available-room)
        by value available-room 64 returning rc
    if rc <= 0 perform disconnect exit paragraph end-if
    add rc to rx-size
    move 1 to frame-start
    perform until frame-start > rx-size
        move 0 to shut done-now
        perform read-frame
        if done-now = 0
            compute remaining = rx-size - frame-start + 1
            if remaining >= max-wire
                perform disconnect
            else
                allocate remaining characters returning tail-ptr(conn)
                set address of tail-data to tail-ptr(conn)
                move wire(frame-start:remaining) to tail-data(1:remaining)
                move remaining to tail-len(conn)
            end-if
            exit paragraph
        end-if
        perform respond
        if shut = 1 perform disconnect exit paragraph end-if
        move next-start to frame-start
    end-perform.

disconnect.
    call static "close" using by value conn returning rc.

read-frame.
    move frame-start to header-stop
    perform until header-stop + 3 > rx-size
        if wire(header-stop:4) = x"0d0a0d0a" exit perform end-if
        add 1 to header-stop
    end-perform
    if header-stop + 3 > rx-size exit paragraph end-if
    compute body-start = header-stop + 4
    move 0 to is-tea is-stop used has-spirit menu-bad got-type
    move -1 to body-size
    move 200 to status-no
    if header-stop - frame-start < 20
        perform malformed exit paragraph
    end-if
    if wire(frame-start:5) not = "BREW " and "POST "
        perform malformed exit paragraph
    end-if
    compute posn = frame-start + 5
    perform target-pot
    if shut = 1 exit paragraph end-if
    if posn + 9 > header-stop or wire(posn:11) not = " HTTP/1.1" & nl
        perform malformed exit paragraph
    end-if
    add 11 to posn
    perform until posn >= header-stop
        perform header-line
        if status-no = 400 exit paragraph end-if
        compute posn = field-end + 2
    end-perform
    if got-type = 0 or (body-size not = 4 and 5)
        perform malformed exit paragraph
    end-if
    compute next-start = body-start + body-size
    if next-start > rx-size + 1 exit paragraph end-if
    evaluate true
        when body-size = 4 and wire(body-start:4) = "stop"
            move 1 to is-stop
        when body-size = 5 and wire(body-start:5) = "start"
            continue
        when other
            perform malformed exit paragraph
    end-evaluate
    if is-tea = 1
        move 418 to status-no
    else
        if menu-bad = 1 move 406 to status-no end-if
    end-if
    move 1 to done-now.

malformed.
    move 400 to status-no
    move 1 to shut done-now.

target-pot.
    if wire(posn:1) not = "/"
        move posn to first-byte
        perform until posn >= header-stop or wire(posn:1) = ":"
            add 1 to posn
        end-perform
        compute scheme-size = posn - first-byte
        if scheme-size < 1 or posn + 3 >= header-stop or wire(posn:3) not = "://"
            perform malformed exit paragraph
        end-if
        evaluate wire(first-byte:scheme-size)
            when "koffie"
            when "q%C3%A6hv%C3%A6"
            when "%D9%82%D9%87%D9%88%D8%A9"
            when "akeita"
            when "koffee"
            when "kahva"
            when "kafe"
            when "caf%C3%E8"
            when "%E5%92%96%E5%95%A1"
            when "kava"
            when "k%C3%A1va"
            when "kaffe"
            when "coffee"
            when "kafo"
            when "kohv"
            when "kahvi"
            when "%4Baffee"
            when "%CE%BA%CE%B1%CF%86%CE%AD"
            when "%E0%A4%95%E0%A5%8C%E0%A4%AB%E0%A5%80"
            when "%E3%82%B3%E3%83%BC%E3%83%92%E3%83%BC"
            when "%EC%BB%A4%ED%94%BC"
            when "%D0%BA%D0%BE%D1%84%D0%B5"
            when "%E0%B8%81%E0%B8%B2%E0%B9%81%E0%B8%9F"
                continue
            when other
                perform malformed exit paragraph
        end-evaluate
        add 3 to posn
        move posn to first-byte
        perform until posn >= header-stop or wire(posn:1) = "/" or " "
            add 1 to posn
        end-perform
        if posn = first-byte perform malformed exit paragraph end-if
    end-if
    if posn + 5 >= header-stop or wire(posn:5) not = "/pot-"
        perform malformed exit paragraph
    end-if
    add 5 to posn
    if wire(posn:1) is not numeric perform malformed exit paragraph end-if
    move 1 to is-tea
    perform until posn >= header-stop or wire(posn:1) is not numeric
        if wire(posn:1) not = "0" move 0 to is-tea end-if
        add 1 to posn
    end-perform.

header-line.
    move posn to field-end
    perform until field-end >= header-stop or wire(field-end:2) = nl
        add 1 to field-end
    end-perform
    move posn to j
    perform until j >= field-end or wire(j:1) = ":"
        add 1 to j
    end-perform
    if j = posn or j >= field-end perform malformed exit paragraph end-if
    compute name-size = j - posn
    add 1 to j
    perform until j >= field-end or (wire(j:1) not = space and x"09")
        add 1 to j
    end-perform
    move field-end to last-byte
    perform until last-byte <= j or (wire(last-byte - 1:1) not = space and x"09")
        subtract 1 from last-byte
    end-perform
    compute field-size = last-byte - j
    evaluate function lower-case(wire(posn:name-size))
        when "content-length"
            if body-size not = -1 or field-size < 1 or field-size > 6
                perform malformed exit paragraph
            end-if
            if wire(j:field-size) is not numeric perform malformed exit paragraph end-if
            move 0 to body-size
            perform until j >= last-byte
                compute body-size = body-size * 10 + function ord(wire(j:1)) - 49
                add 1 to j
            end-perform
        when "content-type"
            if field-size < 1 perform malformed exit paragraph end-if
            if wire(j:field-size) = "message/coffeepot" or "application/coffee-pot-command"
                move 1 to got-type
            else
                perform malformed
            end-if
        when "accept-additions"
            if is-tea = 0 perform read-flavors end-if
        when "connection"
            if field-size = 5 and function lower-case(wire(j:5)) = "close"
                move 1 to shut
            end-if
        when "transfer-encoding"
            perform malformed
    end-evaluate.

read-flavors.
    perform until j >= last-byte
        perform until j >= last-byte or
            (wire(j:1) not = space and x"09" and ",")
            add 1 to j
        end-perform
        if j >= last-byte exit perform end-if
        move j to first-byte
        perform until j >= last-byte or wire(j:1) = "," or ";" or space or x"09"
            add 1 to j
        end-perform
        compute unit-size = j - first-byte
        if unit-size < 1 or unit-size > 13
            move 1 to menu-bad exit paragraph
        end-if
        move wire(first-byte:unit-size) to flavor
        move 0 to name-ok
        evaluate flavor
            when "Cream" when "Half-and-half" when "Whole-milk"
            when "Part-Skim" when "Skim" when "Non-Dairy"
            when "Vanilla" when "Almond" when "Raspberry" when "Chocolate"
                move 1 to name-ok
            when "Whisky" when "Rum" when "Kahlua" when "Aquavit"
                move 2 to name-ok
            when other
                move 1 to menu-bad exit paragraph
        end-evaluate
        move 1000000000 to priority-no
        perform trim-left
        perform until j >= last-byte or wire(j:1) = ","
            if wire(j:1) not = ";" perform malformed exit paragraph end-if
            add 1 to j
            perform trim-left
            if j >= last-byte or (wire(j:1) not = "q" and "Q")
                perform malformed exit paragraph
            end-if
            add 1 to j
            perform trim-left
            if j >= last-byte or wire(j:1) not = "=" perform malformed exit paragraph end-if
            add 1 to j
            perform trim-left
            perform read-weight
            if status-no = 400 exit paragraph end-if
            perform trim-left
        end-perform
        if priority-no > 0
            if used = cap perform malformed exit paragraph end-if
            if name-ok = 2 move 1 to has-spirit end-if
            add 1 to used
            move used to place-no
            *> A strict comparison preserves the request order of equally weighted names.
            perform until place-no <= 1 or rank-no(place-no - 1) >= priority-no
                move requested-item(place-no - 1) to requested-item(place-no)
                subtract 1 from place-no
            end-perform
            move priority-no to rank-no(place-no)
            move flavor to order-name(place-no)
            move unit-size to order-size(place-no)
        end-if
    end-perform.

trim-left.
    perform until j >= last-byte or (wire(j:1) not = space and x"09")
        add 1 to j
    end-perform.

read-weight.
    if j >= last-byte perform malformed exit paragraph end-if
    evaluate wire(j:1)
        when "1" move 1000000000 to priority-no add 1 to j
        when "0" move 0 to priority-no add 1 to j
        when "." move 0 to priority-no
        when other perform malformed exit paragraph
    end-evaluate
    if j < last-byte and wire(j:1) = "."
        add 1 to j
        move 100000000 to q-factor
        perform until j >= last-byte or wire(j:1) is not numeric
            if q-factor = 0 perform malformed exit paragraph end-if
            compute priority-no = priority-no + (function ord(wire(j:1)) - 49) * q-factor
            divide 10 into q-factor
            add 1 to j
        end-perform
        if priority-no > 1000000000 perform malformed end-if
    end-if.

respond.
    move 1 to tx-pos tip
    string "HTTP/1.1 " into packet pointer tx-pos
    evaluate status-no
        when 200
            string "200 OK" nl "Safe: " into packet pointer tx-pos
            if has-spirit = 1
                string "no" nl into packet pointer tx-pos
            else
                string "if-user-awake" nl into packet pointer tx-pos
            end-if
            evaluate true
                when is-stop = 1
                    string "stopped" into contents pointer tip
                when used = 0
                    string "black" into contents pointer tip
                when other
                    perform varying j from 1 by 1 until j > used
                        if j > 1 string ", " into contents pointer tip end-if
                        string order-name(j)(1:order-size(j)) into contents pointer tip
                    end-perform
            end-evaluate
        when 418
            string "418 I'm a teapot" nl into packet pointer tx-pos
            string "short and stout" into contents pointer tip
        when 406
            string "406 Not Acceptable" nl into packet pointer tx-pos
            string "Cream, Half-and-half, Whole-milk, Part-Skim, Skim, "
                "Non-Dairy, Vanilla, Almond, Raspberry, Chocolate, "
                "Whisky, Rum, Kahlua, Aquavit" into contents pointer tip
        when other
            string "400 Bad Request" nl into packet pointer tx-pos
            string "bad request" into contents pointer tip
    end-evaluate
    subtract 1 from tip
    move tip to size-text
    if shut = 1 string "Connection: close" nl into packet pointer tx-pos end-if
    string "Content-Type: text/plain" nl "Content-Length: "
        function trim(size-text leading) nl nl contents(1:tip)
        into packet pointer tx-pos
    move 1 to sent-bytes
    perform until sent-bytes >= tx-pos
        compute remaining = tx-pos - sent-bytes
        call static "send" using by value conn by reference packet(sent-bytes:remaining)
            by value remaining 16384 returning rc
        if rc <= 0 move 1 to shut exit perform end-if
        add rc to sent-bytes
    end-perform.
end program siphon.
