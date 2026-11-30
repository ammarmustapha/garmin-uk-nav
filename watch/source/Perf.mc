import Toybox.Lang;
import Toybox.System;

// Lab instrumentation for Navigate (simulator builds only: the sim build
// script flips ON to true). Prints one line per frame and per network event
// to the monkeydo log; analysed by the round's perf script. Off in every
// release build, where each call returns at the first test.
module Perf {
    const ON = false;

    var _fixAt as Number = 0;
    var _lastFrame as Number = 0;
    var _peak as Number = 0;

    // A GPS fix arrived (time to screen is measured to the end of the next frame).
    function fix() as Void {
        if (ON && _fixAt == 0) {
            _fixAt = System.getTimer();
        }
    }

    // End of a Navigate frame that started at t0. hdgErr: degrees between the
    // heading the walker needs and the heading the map was drawn at.
    function frame(t0 as Number, hdgErr as Number, tag as String) as Void {
        if (!ON) {
            return;
        }
        var now = System.getTimer();
        var f2s = (_fixAt > 0) ? (now - _fixAt) : -1;
        _fixAt = 0;
        var gap = (_lastFrame > 0) ? (now - _lastFrame) : 0;
        _lastFrame = now;
        var mem = System.getSystemStats().usedMemory;
        if (mem > _peak) {
            _peak = mem;
        }
        System.println("PERF f t=" + now + " dms=" + (now - t0) + " f2s=" + f2s + " gap=" + gap +
            " mem=" + mem + " peak=" + _peak + " herr=" + hdgErr + " " + tag);
    }

    function ev(what as String) as Void {
        if (ON) {
            System.println("PERF e t=" + System.getTimer() + " " + what);
        }
    }
}
