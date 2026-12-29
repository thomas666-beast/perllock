use strict;
use warnings;
use Test::More;
use lib 'lib';
use Cwd qw(abs_path);
use File::Spec;
use File::Temp qw(tempdir);
use File::Path qw(remove_tree);
use PerlLock::Lock;

plan skip_all => 'set PERLLOCK_LIVE=1 to run live tests' unless $ENV{PERLLOCK_LIVE};
plan skip_all => 'cpanm not found in PATH'
    unless grep { -x File::Spec->catfile($_, 'cpanm') } File::Spec->path;

my $bin = abs_path('bin/perllock');

sub sh {
    my ($cmd) = @_;
    local $ENV{PERL5LIB} = '';
    my $out = `$cmd 2>&1`;
    return ($? >> 8, $out);
}

sub spew { open my $f, '>', $_[0] or die "$_[0]: $!"; print {$f} $_[1]; close $f }

sub perllock { my ($dir, @a) = @_; return sh(join ' ', qq{cd "$dir" &&}, map { qq{"$_"} } $^X, $bin, @a) }

sub tt_version {
    my ($dir) = @_;
    return sh(qq{cd "$dir" && "$^X" "$bin" exec "$^X" -MTry::Tiny -e 'print \$Try::Tiny::VERSION'});
}

{
    my $p = abs_path(tempdir(CLEANUP => 1));
    spew("$p/cpanfile", "requires 'Try::Tiny', '0.30';\n");

    my ($rc, $out) = perllock($p, 'install');
    is($rc, 0, 'fresh install succeeds') or diag $out;
    ok(-f "$p/local/lib/perl5/Try/Tiny.pm", 'Try::Tiny installed into local/');
    ok(-f "$p/perl.lock", 'lock written');

    my $lock = PerlLock::Lock->read_lock("$p/perl.lock");
    my ($dist) = grep { /^Try-Tiny-/ } keys %$lock;
    ok($dist, 'lock contains Try-Tiny') or diag explain $lock;

    ($rc, $out) = perllock($p, 'check');
    is($rc, 0, 'check passes after install') or diag $out;

    remove_tree("$p/local");
    ($rc, $out) = perllock($p, 'install');
    is($rc, 0, 'rebuild from lock succeeds') or diag $out;
    my ($rc2, $ver) = tt_version($p);
    is($rc2, 0, 'exec works') or diag $ver;
    is($ver, $lock->{$dist}{version}, 'rebuilt version matches lock');
}

{
    my $p = abs_path(tempdir(CLEANUP => 1));
    spew("$p/cpanfile", "requires 'Try::Tiny';\n");
    PerlLock::Lock->write_lock("$p/perl.lock", {
        'Try-Tiny-0.30' => {
            pathname => 'E/ET/ETHER/Try-Tiny-0.30.tar.gz',
            version  => '0.30',
            provides => { 'Try::Tiny' => '0.30' },
        },
    });

    my ($rc, $out) = perllock($p, 'install');
    is($rc, 0, 'pinned install succeeds') or diag $out;
    my ($rc2, $ver) = tt_version($p);
    is($ver, '0.30', 'pinned to 0.30 even if CPAN has newer') or diag $ver;

    ($rc, $out) = perllock($p, 'check');
    is($rc, 0, 'check passes on pinned project') or diag $out;
}

done_testing;
