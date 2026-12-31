// Run by bin/ci-image-automation.sh, copied into image-automation-controller's internal/update package at the version
// the cluster runs, so it uses Flux's own setter code. CI_POLICIES is a JSON list of the ImagePolicies, {name, image,
// pattern, range}, and CI_INPUT a folder with copies of the files that have the markers, at their repository paths.
//
// TestCIImageAutomationPolicies checks each policy picks the latest x.y.z release in its range from sample tags, and
// not a pre-release, a v prefixed or two part tag, or the next major version.
//
// TestCIImageAutomationSetters runs the setters with each policy's latest release at <major>.999.0 and checks that only
// the marked lines change, and every one of them, so the automation's commits change only the pinned versions and
// don't reformat the files, e.g. remove their blank lines.
package update

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/Masterminds/semver/v3"
	"github.com/go-logr/logr"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	reflectorv1 "github.com/fluxcd/image-reflector-controller/api/v1"
)

type ciPolicy struct {
	Name    string `json:"name"`
	Image   string `json:"image"`
	Pattern string `json:"pattern"`
	Range   string `json:"range"`
}

func ciPolicies(t *testing.T) []ciPolicy {
	var policies []ciPolicy
	if err := json.Unmarshal([]byte(os.Getenv("CI_POLICIES")), &policies); err != nil {
		t.Fatalf("CI_POLICIES: %v", err)
	}
	if len(policies) == 0 {
		t.Fatal("CI_POLICIES has no policies")
	}
	return policies
}

func ciMajor(t *testing.T, p ciPolicy) int {
	var major int
	if _, err := fmt.Sscanf(p.Range, "%d.x", &major); err != nil {
		t.Fatalf("policy %s: range %q isn't <major>.x", p.Name, p.Range)
	}
	return major
}

// The latest tag as image-reflector-controller picks it: the tags that match filterTags' pattern, then the highest
// that satisfies the semver range
func ciLatest(p ciPolicy, tags []string) (string, error) {
	pattern, err := regexp.Compile(p.Pattern)
	if err != nil {
		return "", err
	}
	constraint, err := semver.NewConstraint(p.Range)
	if err != nil {
		return "", err
	}
	var latest *semver.Version
	for _, tag := range tags {
		if !pattern.MatchString(tag) {
			continue
		}
		v, err := semver.NewVersion(tag)
		if err != nil || !constraint.Check(v) {
			continue
		}
		if latest == nil || v.GreaterThan(latest) {
			latest = v
		}
	}
	if latest == nil {
		return "", fmt.Errorf("no tag matches")
	}
	return latest.Original(), nil
}

func TestCIImageAutomationPolicies(t *testing.T) {
	for _, p := range ciPolicies(t) {
		n := ciMajor(t, p)
		tags := []string{
			fmt.Sprintf("%d.2.0", n), fmt.Sprintf("%d.10.0", n), fmt.Sprintf("%d.9.9", n), "latest",
			fmt.Sprintf("%d.11.0-claude-issue-48-20261230-1222-261230-153100", n), fmt.Sprintf("%d.12.0-rc.1", n),
			fmt.Sprintf("v%d.13.0", n), fmt.Sprintf("%d.14", n), fmt.Sprintf("%d.0.0", n+1),
		}
		want := fmt.Sprintf("%d.10.0", n)
		got, err := ciLatest(p, tags)
		if err != nil || got != want {
			t.Errorf("policy %s, filterTags %q and range %q: picked %q (%v) from %v, want %s",
				p.Name, p.Pattern, p.Range, got, err, tags, want)
		}
	}
}

var ciMarker = regexp.MustCompile(`# \{"\$imagepolicy": "[^"]+"\}\s*$`)

func TestCIImageAutomationSetters(t *testing.T) {
	in := os.Getenv("CI_INPUT")
	out := t.TempDir()
	var policies []reflectorv1.ImagePolicy
	for _, p := range ciPolicies(t) {
		policies = append(policies, reflectorv1.ImagePolicy{
			ObjectMeta: metav1.ObjectMeta{Name: p.Name, Namespace: "flux-system"},
			Status: reflectorv1.ImagePolicyStatus{LatestRef: &reflectorv1.ImageRef{
				Name: p.Image, Tag: fmt.Sprintf("%d.999.0", ciMajor(t, p))}},
		})
	}
	result, err := UpdateWithSetters(logr.Discard(), in, out, policies)
	if err != nil {
		t.Fatalf("the setters failed: %v", err)
	}
	for _, c := range result.Changes() {
		t.Logf("%s: %s -> %s", c.Setter, c.OldValue, c.NewValue)
	}
	err = filepath.Walk(in, func(path string, info os.FileInfo, err error) error {
		if err != nil || info.IsDir() {
			return err
		}
		rel, _ := filepath.Rel(in, path)
		before, _ := os.ReadFile(path)
		after, err := os.ReadFile(filepath.Join(out, rel))
		if err != nil {
			t.Errorf("%s: the setters didn't write it: %v", rel, err)
			return nil
		}
		b := strings.Split(string(before), "\n")
		a := strings.Split(string(after), "\n")
		if len(a) != len(b) {
			t.Errorf("%s: the setters change its number of lines, %d to %d, e.g. they remove blank lines: "+
				"remove them, and use one space before a comment, see local-cluster/flux/image-automation.yaml", rel, len(b), len(a))
			return nil
		}
		for i := range b {
			marked := ciMarker.MatchString(b[i])
			switch {
			case marked && a[i] == b[i]:
				t.Errorf("%s:%d: the setters don't change the marked line: %s", rel, i+1, b[i])
			case !marked && a[i] != b[i]:
				t.Errorf("%s:%d: the setters reformat an unmarked line, write it as they do:\n  -%s\n  +%s", rel, i+1, b[i], a[i])
			case marked && !strings.Contains(a[i], ".999.0"):
				t.Errorf("%s:%d: the setters don't write the new version: %s", rel, i+1, a[i])
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}
