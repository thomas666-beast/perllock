use strict;
use warnings;
use Test::More;
use lib 'lib';
use Digest::SHA ();
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP ();
use PerlLock;
use PerlLock::Lock;

our $CONTENT = 'original';
our $SAVE    = 1;
my  $PATH    = 'E/ET/ETHER/Try-Tiny-0.31.tar.gz';

sub spew {
    my ($path, $text) = @_;
    my ($dir) = $path =~ m{\A(.*)/[^/]+\z};
    make_path($dir) if defined $dir && !-d $dir;
    open my $f, '>', $path or die "$path: $!";
    print {$f} $text;
    close $f;
}

sub runner {
    return sub {
        my @c = @_;
        my ($i) = grep { $c[$_] eq '-L' } 0 .. $#c;
        my $meta = "$c[$i+1]/lib/perl5/x86_64-linux/.meta/Try-Tiny-0.31";
        make_path($meta);
        spew("$meta/install.json", JSON::PP::encode_json({
            name => 'Try::Tiny', version => '0.31', dist => 'Try-Tiny-0.31',
            pathname => $PATH,
            provides => { 'Try::Tiny' => { file => 'x.pm', version => '0.31' } },
        }));
        if ($SAVE) {
            my ($j) = grep { $c[$_] eq '--save-dists' } 0 .. $#c;
            spew("$c[$j+1]/authors/id/$PATH", $CONTENT) if defined $j;
        }
        return 0;
    };
}

my $p = tempdir(CLEANUP => 1);
spew("$p/cpanfile", "requires 'Try::Tiny';\n");

PerlLock->new(root => $p, runner => runner())->install;
my $lock = PerlLock::Lock->read_lock("$p/perl.lock");
is($lock->{'Try-Tiny-0.31'}{sha256}, Digest::SHA::sha256_hex('original'), 'sha256 stored in lock');
ok(!-e "$p/local.dists", 'saved tarballs cleaned up');

PerlLock->new(root => $p, runner => runner())->install;
pass('locked install with matching tarball succeeds');

spew("$p/local/marker", 'x');
{
    local $CONTENT = 'evil';
    ok(!eval { PerlLock->new(root => $p, runner => runner())->install; 1 }, 'tampered tarball rejected');
    like($@, qr/sha256 mismatch for Try-Tiny-0\.31/, 'mismatch message');
    ok(-e "$p/local/marker", 'old local survives tamper');
    ok(!-e "$p/local.tmp" && !-e "$p/local.dists", 'temp dirs cleaned');
}
{
    local $SAVE = 0;
    ok(!eval { PerlLock->new(root => $p, runner => runner())->install; 1 }, 'missing tarball rejected');
    like($@, qr/no tarball saved for Try-Tiny-0\.31/, 'missing tarball message');
}

{
    my $copy = PerlLock::Lock->read_lock("$p/perl.lock");
    delete $_->{sha256} for values %$copy;
    PerlLock::Lock->write_lock("$p/perl.lock", $copy);
    local $CONTENT = 'anything';
    PerlLock->new(root => $p, runner => runner())->install;
    pass('lock without sha256 still installs');
}

{
    local $CONTENT = 'new';
    PerlLock->new(root => $p, runner => runner())->install(update => 1);
    my $l = PerlLock::Lock->read_lock("$p/perl.lock");
    is($l->{'Try-Tiny-0.31'}{sha256}, Digest::SHA::sha256_hex('new'), '--update refreshes hash');
}

done_testing;
