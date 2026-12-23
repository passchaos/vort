"""Remove hardware counting and fixed affinity from the retained Go observation driver."""
def clockless(s):
    start = s.index('\tb, err := os.ReadFile(fmt.Sprintf("/proc/self/task/')
    end = s.index('\n}', start)
    s = s[:start]+s[end:]
    s = s.replace('\n\t"strings"', '')
    start = s.index('\t\tif repeat > 0 {\n\t\t\tq.count')
    end = s.index('\n\t\tif n < 0', start)
    s = s[:start]+'\t\tn, err = call()'+s[end:]
    start = s.index('\tif repeat > 0 {\n\t\tfor i := 0; i < 32; i++')
    end = s.index('\n\treturn res', start)
    s = s[:start]+s[end:]
    source = '\tp.counter = openCounter()\n\tdefer syscall.Close(int(p.counter))\n'
    assert s.count(source) == 1 and s.count('CPU: 4,') == 1
    return s.replace(source,'').replace('CPU: 4,', 'CPU: -1,')
