use strict;
use warnings;
use Test::More;
use lib 'lib';
use Cwd qw(abs_path);
use Digest::SHA ();
use File::Basename qw(dirname);
use File::Copy ();
use File::Find ();
use File::Path qw(make_path);
use File::Spec ();
use File::Temp qw(tempdir);
use PerlLock::Release;

plan skip_all => 'git not available' unless system('git --version >/dev/null 2>&1') == 0;

sub copy_tree {
    my ($from, $to) = @_;
    File::Find::find({ no_chdir => 1, wanted => sub {
        my $f = $File::Find::name;
        my $dest = "$to/" . File::Spec->abs2rel($f, $from);
        if (-d $f) { make_path($dest) }
        else { make_path(dirname($dest)); File::Copy::copy($f, $dest) or die "copy $f: $!" }
    } }, $from);
}

sub git { system('git', '-C', $_[0], @_[1 .. $#_]) == 0 or die "git @_ failed" }
sub gitout { open my $p, '-|', 'git', '-C', $_[0], @_[1 .. $#_] or die; local $/; my $o = <$p>; close $p; $o }

my $real = abs_path('.');
my $p = tempdir(CLEANUP => 1);
copy_tree("$real/$_", "$p/$_") for qw(bin lib);
open my $gi, '>', "$p/.gitignore" or die; print {$gi} "dist/\n"; close $gi;
git($p, 'init', '-q');
git($p, 'config', 'user.email', 't@example.com');
git($p, 'config', 'user.name', 'tester');
git($p, 'add', '.');
git($p, 'commit', '-q', '-m', 'init');

like(PerlLock::Release->version($p), qr/\A\d+(?:\.\d+)*\z/, 'version is read');
ok(!eval { PerlLock::Release->set_version($p, '1.x'); 1 }, 'bad version rejected');
like($@, qr/invalid version/, 'bad version message');

ok(PerlLock::Release->is_clean($p), 'fresh repo is clean');
ok(!PerlLock::Release->tag_exists($p, '9.9.9'), 'no such tag');

my $r = PerlLock::Release->release($p, bump => '9.9.9', tag => 1, skip_tests => 1);
is($r->{version}, '9.9.9', 'release version');
ok(-x $r->{file}, 'dist file is executable');
is(PerlLock::Release->version($p), '9.9.9', 'version bumped in source');

open my $fh, '<', $r->{file} or die; binmode $fh;
my $sha = Digest::SHA->new(256)->addfile($fh)->hexdigest; close $fh;
is($sha, $r->{sha256}, 'reported sha matches file');
open my $sf, '<', $r->{sha_file} or die; my $line = <$sf>; close $sf;
is($line, "$sha  perllock-9.9.9\n", 'sha256 file in sha256sum format');

like(gitout($p, 'tag', '-l'), qr/^v9\.9\.9$/m, 'tag created');
is(gitout($p, 'log', '-1', '--format=%s'), "Release 9.9.9\n", 'bump committed');
ok(PerlLock::Release->is_clean($p), 'tree clean after release');

ok(!eval { PerlLock::Release->release($p, tag => 1, skip_tests => 1); 1 }, 'existing tag refused');
like($@, qr/tag v9\.9\.9 already exists/, 'tag message');

ok(!eval { PerlLock::Release->release($p, bump => 'abc', skip_tests => 1); 1 }, 'invalid bump refused');
like($@, qr/invalid version/, 'invalid bump message');
is(PerlLock::Release->version($p), '9.9.9', 'source untouched after invalid bump');

open my $junk, '>', "$p/junk.txt" or die; close $junk;
ok(!eval { PerlLock::Release->release($p, skip_tests => 1); 1 }, 'dirty tree refused');
like($@, qr/uncommitted changes/, 'dirty message');
my $ok = eval { PerlLock::Release->release($p, skip_tests => 1, allow_dirty => 1); 1 };
ok($ok, '--allow-dirty overrides') or diag $@;

done_testing;
