package main

import (
    "bytes"
    "encoding/json"
    "fmt"
    "os"
    "runtime"
    "strconv"
    "syscall"
    "time"
    "unsafe"

    "github.com/klauspost/compress/zstd"
)

type Sample struct {
    WallNS int64 `json:"wall_ns"`
    ThreadNS int64 `json:"thread_ns"`
    Allocations uint64 `json:"allocations"`
    AllocBytes uint64 `json:"alloc_bytes"`
}

func must(err error) { if err != nil { panic(err) } }
func threadTime() int64 {
    var ts syscall.Timespec
    const clockThreadCPUTimeID = 3 // Linux CLOCK_THREAD_CPUTIME_ID
    _, _, errno := syscall.RawSyscall(syscall.SYS_CLOCK_GETTIME, clockThreadCPUTimeID, uintptr(unsafe.Pointer(&ts)), 0)
    if errno != 0 { panic(errno) }
    return ts.Nano()
}
func main() {
    runtime.GOMAXPROCS(1)
    runtime.LockOSThread()
    wire,err:=os.ReadFile(os.Args[1]);must(err)
    plain,err:=os.ReadFile(os.Args[2]);must(err)
    rounds,err:=strconv.Atoi(os.Args[3]);must(err)
    dec,err:=zstd.NewReader(nil,zstd.WithDecoderConcurrency(1),zstd.WithDecodeAllCapLimit(true));must(err)
    defer dec.Close()
    head:=bytes.Repeat([]byte{0xa5},64)
    store:=make([]byte,len(plain)+2*len(head))
    src:=append([]byte(nil),wire...)
    samples:=make([]Sample,0,rounds)
    for i:=-1;i<rounds;i++ {
        for j:=range store {store[j]=0xa5}
        dst:=store[len(head):len(head):len(head)+len(plain)]
        var before,after runtime.MemStats
        runtime.ReadMemStats(&before)
        cpu:=threadTime()
        start:=time.Now()
        got,err:=dec.DecodeAll(src,dst)
        elapsed:=time.Since(start)
        cpu=threadTime()-cpu
        runtime.ReadMemStats(&after)
        must(err)
        if len(got)!=len(plain) || &got[0]!=&store[len(head)] || !bytes.Equal(got,plain) || !bytes.Equal(wire,src) || !bytes.Equal(store[:len(head)],head) || !bytes.Equal(store[len(head)+len(plain):],head) {
            panic(fmt.Errorf("public DecodeAll result or guards differ"))
        }
        if i>=0 {samples=append(samples,Sample{elapsed.Nanoseconds(),cpu,after.Mallocs-before.Mallocs,after.TotalAlloc-before.TotalAlloc})}
    }
    must(json.NewEncoder(os.Stdout).Encode(samples))
}
