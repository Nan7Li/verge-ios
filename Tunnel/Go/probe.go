//go:build verge_probe

package main

import (
	"fmt"
	"os"
	"runtime"
	"runtime/debug"
	"runtime/pprof"
	"strings"
)

// Only in the builds of tools/bench.sh: "heap <file>", "cpu <file>" and "cpu off" on the standard input.
func init() {
	probe = func(line string) bool {
		what, file, _ := strings.Cut(line, " ")
		switch {
		case what == "heap":
			debug.FreeOSMemory()
			var m runtime.MemStats
			runtime.ReadMemStats(&m)
			out, _ := os.Create(file)
			_ = pprof.WriteHeapProfile(out)
			_ = out.Close()
			mb := func(n uint64) float64 { return float64(n) / (1 << 20) }
			_ = os.WriteFile(file+".txt", []byte(fmt.Sprintf("live %.1f, in spans %.1f, stacks %.1f, runtime %.1f, held %.1f MB; %d goroutines, %d collections, GC CPU %.1f%%\n",
				mb(m.HeapAlloc), mb(m.HeapInuse), mb(m.StackInuse), mb(m.MSpanSys+m.MCacheSys+m.BuckHashSys+m.GCSys+m.OtherSys), mb(m.Sys-m.HeapReleased), runtime.NumGoroutine(), m.NumGC, m.GCCPUFraction*100)), 0o644)
		case what == "cpu" && file == "off":
			pprof.StopCPUProfile()
		case what == "cpu":
			out, _ := os.Create(file)
			_ = pprof.StartCPUProfile(out)
		default:
			return false
		}
		return true
	}
}
