use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use Cwd qw(abs_path);

plan skip_all => 'set PERLLOCK_LIVE=1' unless $ENV{PERLLOCK_LIVE};
my $cpanm = `command -v cpanm 2>/dev/null`;
chomp $cpanm;
plan skip_all => 'cpanm not found' unless $cpanm;

my $bin = abs_path('bin/perllock');
my $lib = abs_path('lib');
my $pl  = "$^X -I$lib $bin";

sub sh { my ($c) = @_; my $o = `$c 2>&1`; return ($? >> 8, $o) }

my $info = `cpanm --info Try::Tiny 2>/dev/null`;
is($? >> 8, 0, 'cpanm --info exits 0');
like($info, qr{^[A-Z0-9-]+/Try-Tiny-[\d._]+\.tar\.gz$}m, 'cpanm --info prints AUTHOR/Dist-ver.tar.gz');
diag("cpanm --info output: $info");

my $d = tempdir(CLEANUP => 1);
open my $cf, '>', "$d/cpanfile" or die $!;
print {$cf} "requires 'Try::Tiny';\n";
close $cf;

my ($rc, $out) = sh("cd '$d' && $pl install");
is($rc, 0, 'fresh install') or diag $out;
ok(-f "$d/perl.lock", 'perl.lock written');
ok(-f "$d/local/lib/perl5/Try/Tiny.pm", 'module installed');

($rc, $out) = sh("cd '$d' && rm -rf local && $pl install");
is($rc, 0, 'pinned install from perl.lock (mirror-index)') or diag $out;
ok(-f "$d/local/lib/perl5/Try/Tiny.pm", 'pinned install produced the module');

($rc, $out) = sh("cd '$d' && $pl bundle");
is($rc, 0, 'bundle') or diag $out;
ok(-f "$d/vendor/cache/modules/02packages.details.txt.gz", 'index written');
my $tb = `find '$d/vendor/cache/authors' -name 'Try-Tiny-*.tar.gz'`;
ok(length $tb, 'tarball cached');

my ($nrc) = sh('unshare -rn true');
SKIP: {
    skip 'unshare -rn not available', 3 if $nrc;

    ($rc, $out) = sh("cd '$d' && rm -rf local && unshare -rn $pl install --cached");
    is($rc, 0, 'cached install works with no network') or diag $out;
    ok(-f "$d/local/lib/perl5/Try/Tiny.pm", 'cached install produced the module');

    ($rc, $out) = sh("cd '$d' && rm -rf local && unshare -rn $^X -I$lib -MPerlLock "
                   . q{-e 'PerlLock->new(root => ".")->install(cached => 1)'});
    is($rc, 0, 'cached install works with a relative root') or diag $out;
}

done_testing;
