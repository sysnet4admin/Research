package erofsutils

import (
	"archive/tar"
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// 한 디렉터리에 항목이 몰릴 때 변환 시간이 어떻게 느는지 본다(snapshotter-benchmark, 2026-12-02).
func dirTar(n, dirs int) []byte {
	var b bytes.Buffer
	tw := tar.NewWriter(&b)
	for d := 0; d < dirs; d++ {
		tw.WriteHeader(&tar.Header{Name: fmt.Sprintf("d%03d/", d), Typeflag: tar.TypeDir, Mode: 0o755})
	}
	data := []byte("x")
	for i := 0; i < n; i++ {
		tw.WriteHeader(&tar.Header{Name: fmt.Sprintf("d%03d/f%06d.py", i%dirs, i), Mode: 0o644, Size: int64(len(data)), Typeflag: tar.TypeReg})
		tw.Write(data)
	}
	tw.Close()
	return b.Bytes()
}

func TestDirScale(t *testing.T) {
	if os.Getenv("DIRSCALE") == "" {
		t.Skip("DIRSCALE 가 없으면 건너뛴다")
	}
	for _, c := range []struct{ n, d int }{{10000, 1}, {20000, 1}, {40000, 1}, {70651, 1}, {70651, 70}, {140000, 1}} {
		tb := dirTar(c.n, c.d)
		best := 0.0
		for rep := 0; rep < 3; rep++ {
			p := filepath.Join(t.TempDir(), "layer.erofs")
			t0 := time.Now()
			if err := ConvertTarErofs(context.Background(), bytes.NewReader(tb), p, ""); err != nil {
				t.Fatal(err)
			}
			s := time.Since(t0).Seconds()
			if rep == 0 || s < best {
				best = s
			}
		}
		t.Logf("files=%d dirs=%d convert_best_of_3=%.3fs", c.n, c.d, best)
	}
}
