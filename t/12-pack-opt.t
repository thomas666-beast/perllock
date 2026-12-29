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

my $src = "package Foo;\n\n=head1 NAME\n\nFoo - x\n\n=cut\n\nsub a { 1 }\n\n1;\n\n__END__\n\n=head1 MORE\n\ntext\n";
my $s = PerlLock::Pack->strip_pod($src);
unlike($s, qr/=head1/, 'POD removed');
unlike($s, qr/__END__/, 'pure-POD tail removed');
like($s, qr/sub a \{ 1 \}/, 'code kept');
like($s, qr/^#line 8$/m, 'line directive after POD');

like(PerlLock::Pack->strip_pod("package X;\n1;\n__DATA__\n=head1 not pod\n"), qr/=head1 not pod/, '__DATA__ kept raw');
like(PerlLock::Pack->strip_pod("1;\n__END__\nsome data\n"), qr/some data/, '__END__ with data kept');

my %deps = map { $_ => 1 } PerlLock::Pack->find_deps(<<'D');
use strict;
use Foo::Bar qw(x);
require Baz::Qux;
use parent -norequire, 'Base::One', 'Base::Two';
use base qw(Old::Base);
D
ok($deps{$_}, "dep $_ found") for qw(Foo::Bar Baz::Qux Base::One Base::Two Old::Base);
ok(!$deps{qw}, 'qw is not a dependency');

my $t = abs_path(tempdir(CLEANUP => 1));
spew("$t/lib/A.pm", "package A;\nuse B;\nsub n { B::n() . 'A' }\n1;\n");
spew("$t/lib/B.pm", "package B;\nsub n { 'B' }\n1;\n");
spew("$t/lib/C.pm", "package C;\nsub n { 'C' }\n1;\n");
spew("$t/lib/D.pm", "package D;\nsub n { 'D' }\n1;\n");
spew("$t/s.pl", "#!/usr/bin/env perl\nuse strict;\nuse A;\nprint A::n(), \"\\n\";\n");

my $all = PerlLock::Pack->pack_script(script => "$t/s.pl", libs => ["$t/lib"], output => "$t/o/all");
is($all, 4, 'without shake all modules packed');
my $shaken = PerlLock::Pack->pack_script(script => "$t/s.pl", libs => ["$t/lib"], output => "$t/o/shaken", shake => 1);
is($shaken, 2, 'shake keeps only reachable modules');
my $inc = PerlLock::Pack->pack_script(script => "$t/s.pl", libs => ["$t/lib"], output => "$t/o/inc", shake => 1, include => ['D']);
is($inc, 3, '--include adds a module');
is(run_perl($t, "$t/o/shaken"), "BA\n", 'shaken file runs');

spew("$t/pl/Foo/Pod.pm", join '', map { "$_\n" } (
    'package Foo::Pod;', 'use strict;', '', '=head1 NAME', '', 'Foo::Pod - doc doc doc doc doc doc doc doc',
    '', '=cut', '', "sub boom { die 'kaboom' }", '', '1;'));
spew("$t/pod.pl", "#!/usr/bin/env perl\nuse Foo::Pod;\nFoo::Pod::boom();\n");
my ($n1, $st1) = PerlLock::Pack->pack_script(script => "$t/pod.pl", libs => ["$t/pl"], output => "$t/o/pod0");
my ($n2, $st2) = PerlLock::Pack->pack_script(script => "$t/pod.pl", libs => ["$t/pl"], output => "$t/o/pod1", strip_pod => 1, check => 1);
ok($st2->{bytes_out} < $st1->{bytes_out}, 'strip_pod shrinks the module source');
like(run_perl($t, "$t/o/pod1"), qr/kaboom at Foo\/Pod\.pm line 10/, 'line numbers preserved after POD stripping');

spew("$t/bad/Bad.pm", "package Bad;\nsub {;\n1;\n");
spew("$t/bad.pl", "#!/usr/bin/env perl\nuse Bad;\n");
ok(eval { PerlLock::Pack->pack_script(script => "$t/bad.pl", libs => ["$t/bad"], output => "$t/o/bad0"); 1 }, 'packs without check');
ok(!eval { PerlLock::Pack->pack_script(script => "$t/bad.pl", libs => ["$t/bad"], output => "$t/o/bad1", check => 1); 1 }, 'check rejects broken output');
like($@, qr/syntax check/, 'check message');
ok(!-e "$t/o/bad1", 'broken output removed');

my $real = abs_path('.');
my ($c1, $big)   = PerlLock::Pack->pack_script(script => "$real/bin/perllock", libs => ["$real/lib"], output => "$t/o/full");
my ($c2, $small) = PerlLock::Pack->pack_script(script => "$real/bin/perllock", libs => ["$real/lib"], output => "$t/o/small", strip_pod => 1, shake => 1);
ok($small->{bytes_out} <= $big->{bytes_out}, 'optimized perllock is not larger');
is(run_perl($t, "$t/o/small", 'version'), "perllock $PerlLock::VERSION\n", 'optimized perllock runs');

{
    spew("$t/proj/lib/Foo/Bar.pm", "package Foo::Bar;\n\n=head1 X\n\n=cut\n\nsub hi { 1 }\n1;\n");
    spew("$t/proj/script.pl", "#!/usr/bin/env perl\nuse Foo::Bar;\nprint Foo::Bar::hi(), \"\\n\";\n");
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my $cli = PerlLock::CLI->new(cwd => "$t/proj", out => $o, err => $e);
    is($cli->run('pack', 'script.pl', '-I', 'lib', '-o', 'dist/p', '--strip-pod', '--shake'), 0, 'CLI pack with options') or diag $err;
    like($out, qr/packed 1 modules into dist\/p \(\d+ -> \d+ bytes/, 'CLI reports sizes');
}

done_testing;
