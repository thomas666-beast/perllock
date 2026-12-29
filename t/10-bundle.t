use strict;
use warnings;
use Test::More;
use lib 'lib';
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP ();
use PerlLock;
use PerlLock::Lock;
use PerlLock::CLI;

our $CONTENT = 'original';
my  $PATH    = 'E/ET/ETHER/Try-Tiny-0.31.tar.gz';
my  @CALLS;

sub spew {
    my ($path, $text) = @_;
    my ($dir) = $path =~ m{\A(.*)/[^/]+\z};
    make_path($dir) if defined $dir && !-d $dir;
    open my $f, '>', $path or die "$path: $!";
    print {$f} $text;
    close $f;
}
sub slurp { open my $f, '<', $_[0] or die "$_[0]: $!"; local $/; <$f> }
sub flat  { join ' ', @{ $_[0] } }

sub runner {
    return sub {
        my @c = @_;
        push @CALLS, [@c];
        my ($i) = grep { $c[$_] eq '-L' } 0 .. $#c;
        my $meta = "$c[$i+1]/lib/perl5/x86_64-linux/.meta/Try-Tiny-0.31";
        make_path($meta);
        spew("$meta/install.json", JSON::PP::encode_json({
            name => 'Try::Tiny', version => '0.31', dist => 'Try-Tiny-0.31',
            pathname => $PATH,
            provides => { 'Try::Tiny' => { file => 'x.pm', version => '0.31' } },
        }));
        my ($j) = grep { $c[$_] eq '--save-dists' } 0 .. $#c;
        spew("$c[$j+1]/authors/id/$PATH", $CONTENT) if defined $j;
        return 0;
    };
}

sub pl { PerlLock->new(root => $p::root, runner => runner()) }

our $p;
$p = tempdir(CLEANUP => 1);
$p::root = $p;
spew("$p/cpanfile", "requires 'Try::Tiny';\n");
pl()->install;

my $tar = "$p/vendor/cache/authors/id/$PATH";
spew("$p/local/marker", 'x');
spew("$p/vendor/cache/authors/id/X/XX/XXX/Old-1.tar.gz", 'old');

@CALLS = ();
is(pl()->bundle, 1, 'bundle reports one distribution');
ok(-f $tar, 'tarball in cache');
is(slurp($tar), 'original', 'tarball content');
ok(-f "$p/vendor/cache/modules/02packages.details.txt.gz", 'index written');
ok(!-e "$p/vendor/cache/authors/id/X/XX/XXX/Old-1.tar.gz", 'stale tarball pruned');
ok(!-e "$p/local.bundle", 'bundle temp dir removed');
ok(-e "$p/local/marker", 'bundle leaves local/ alone');
like(flat($CALLS[0]), qr/--save-dists \Q$p\E\/vendor\/cache/, 'bundle saves into vendor/cache');

@CALLS = ();
pl()->install(cached => 1);
my $cmd = flat($CALLS[0]);
like($cmd, qr/--mirror \Q$p\E\/vendor\/cache --mirror-only/, 'cached install uses the cache as the only mirror');
unlike($cmd, qr/--save-dists/, 'cached install saves nothing');
ok(!-e "$p/local/marker", 'cached install rebuilt local/');

spew($tar, 'evil');
spew("$p/local/marker", 'x');
@CALLS = ();
ok(!eval { pl()->install(cached => 1); 1 }, 'tampered cache rejected');
like($@, qr/sha256 mismatch for Try-Tiny-0\.31/, 'mismatch message');
is(scalar @CALLS, 0, 'cpanm never ran on a tampered cache');
ok(-e "$p/local/marker", 'local/ untouched');

unlink $tar;
ok(!eval { pl()->install(cached => 1); 1 }, 'missing tarball rejected');
like($@, qr/missing from vendor\/cache/, 'missing message');
is(scalar @CALLS, 0, 'cpanm never ran on an incomplete cache');

{
    local $CONTENT = 'evil';
    ok(!eval { pl()->bundle; 1 }, 'bundle rejects a download that differs from the lock');
    like($@, qr/sha256 mismatch for Try-Tiny-0\.31/, 'bundle mismatch message');
    ok(!-e $tar, 'bad tarball removed from cache');
}

ok(!eval { pl()->install(cached => 1, update => 1); 1 }, '--cached with --update refused');
like($@, qr/--cached requires perl\.lock/, 'refusal message');

{
    my $copy = PerlLock::Lock->read_lock("$p/perl.lock");
    delete $_->{sha256} for values %$copy;
    PerlLock::Lock->write_lock("$p/perl.lock", $copy);
    @CALLS = ();
    ok(!eval { pl()->bundle; 1 }, 'bundle needs hashes');
    like($@, qr/no sha256/, 'bundle no-hash message');
    ok(!eval { pl()->install(cached => 1); 1 }, '--cached needs hashes');
    like($@, qr/no sha256/, 'cached no-hash message');
    is(scalar @CALLS, 0, 'cpanm never ran without hashes');
    pl()->install(update => 1);
}

{
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my $cli = PerlLock::CLI->new(cwd => $p, out => $o, err => $e, runner => runner());
    is($cli->run('bundle'), 0, 'CLI bundle ok') or diag $err;
    like($out, qr/bundled 1 distributions/, 'CLI bundle output');
    is($cli->run('install', '--cached'), 0, 'CLI install --cached ok') or diag $err;
}

done_testing;
