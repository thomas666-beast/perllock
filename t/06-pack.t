use strict;
use warnings;
use Test::More;
use lib 'lib';
use Cwd qw(abs_path);
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use PerlLock::Pack;
use PerlLock::CLI;

sub spew {
    my ($path, $text) = @_;
    my ($dir) = $path =~ m{\A(.*)/[^/]+\z};
    make_path($dir) if defined $dir && !-d $dir;
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh;
}

sub run_perl {
    my ($dir, $file, @a) = @_;
    local $ENV{PERL5LIB} = '';
    my $cmd = join ' ', map { qq{"$_"} } $^X, $file, @a;
    return scalar `cd "$dir" && $cmd 2>&1`;
}

my $t = abs_path(tempdir(CLEANUP => 1));

spew("$t/proj/lib/Foo/Bar.pm", "package Foo::Bar;\nuse strict;\nsub hi { 'hi from packed' }\n1;\n");
spew("$t/proj/lib/Foo/Evil.pm", "package Foo::Evil;\nsub text { return <<'X'; }\n__PERLLOCK_EOF__\nX\n1;\n");
spew("$t/proj/script.pl", <<'S');
#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use Foo::Bar;
use Foo::Evil;
print Foo::Bar::hi(), "\n";
print Foo::Evil::text();
S

my $n = PerlLock::Pack->pack_script(
    script => "$t/proj/script.pl",
    libs   => ["$t/proj/lib"],
    output => "$t/out/packed",
);
is($n, 2, 'two modules packed');
ok(-x "$t/out/packed", 'output is executable');
ok(!-e "$t/out/packed.tmp", 'no temp file left');

open my $fh, '<', "$t/out/packed" or die; my $first = <$fh>; close $fh;
is($first, "#!/usr/bin/env perl\n", 'shebang kept first');

make_path("$t/elsewhere");
is(run_perl("$t/elsewhere", "$t/out/packed"),
   "hi from packed\n__PERLLOCK_EOF__\n", 'runs standalone, delimiter collision handled');

spew("$t/proj/boom.pl", "#!/usr/bin/env perl\nuse strict;\ndie 'boom';\n");
PerlLock::Pack->pack_script(script => "$t/proj/boom.pl", libs => [], output => "$t/out/boom");
like(run_perl($t, "$t/out/boom"), qr/boom at boom\.pl line 3/, 'line numbers preserved');

spew("$t/xs/auto/X/X.so", "binary");
spew("$t/xs/X.pm", "package X; 1;\n");
ok(!eval { PerlLock::Pack->pack_script(script => "$t/proj/boom.pl", libs => ["$t/xs"], output => "$t/out/xs", strict_xs => 1); 1 }, 'XS refused in strict mode');
like($@, qr/cannot be packed/, 'XS message');

my ($nx, $stx) = PerlLock::Pack->pack_script(script => "$t/proj/boom.pl", libs => ["$t/xs"], output => "$t/out/xs2");
is($nx, 0, 'XS module is left out by default');
is_deeply($stx->{xs_modules}, ['X'], 'left-out XS module is reported');
ok(scalar @{ $stx->{warnings} }, 'default mode warns about XS');

ok(!eval { PerlLock::Pack->collect_modules(["$t/missing"]); 1 }, 'missing dir dies');

my $real = abs_path('.');
my $count = PerlLock::Pack->pack_script(
    script => "$real/bin/perllock",
    libs   => ["$real/lib"],
    output => "$t/out/perllock",
);
ok($count >= 7, "perllock packs itself ($count modules)");
is(run_perl($t, "$t/out/perllock", 'version'), "perllock $PerlLock::VERSION\n", 'packed perllock runs standalone');
like(run_perl($t, "$t/out/perllock", 'help'), qr/usage: perllock/, 'packed help works');

{
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my $cli = PerlLock::CLI->new(cwd => "$t/proj", out => $o, err => $e);
    is($cli->run('pack', 'script.pl', '-I', 'lib', '-o', 'dist/p'), 0, 'CLI pack ok');
    ok(-x "$t/proj/dist/p", 'CLI output exists');
    like($out, qr/packed 2 modules/, 'CLI reports count');
    is($cli->run('pack', 'script.pl'), 1, 'CLI pack needs -o');
    like($err, qr/usage: perllock pack/, 'CLI usage shown');
}

{
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my $cli = PerlLock::CLI->new(cwd => $t, out => $o, err => $e);
    is($cli->run('pack', 'proj/boom.pl', '-I', 'xs', '-o', 'out/xs3'), 0, 'CLI pack leaves XS out by default');
    like($err, qr/warning: Not packed/, 'CLI prints the XS warning');
    $err = '';
    is($cli->run('pack', 'proj/boom.pl', '-I', 'xs', '-o', 'out/xs4', '--strict-xs'), 1, 'CLI --strict-xs refuses');
    like($err, qr/cannot be packed/, 'CLI --strict-xs explains');
}

done_testing;
