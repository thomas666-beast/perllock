package PerlLock::Check;
use strict;
use warnings;
use version ();
use PerlLock::CPANfile;
use PerlLock::Lock;

sub _ver {
    my ($v) = @_;
    $v = 0 if !defined $v || $v eq 'undef' || $v eq '';
    my $obj = eval { version->parse($v) };
    die "bad version '$v'\n" unless defined $obj;
    return $obj;
}

my %OPS = (
    '>=' => sub { $_[0] >= 0 }, '<=' => sub { $_[0] <= 0 },
    '==' => sub { $_[0] == 0 }, '!=' => sub { $_[0] != 0 },
    '>'  => sub { $_[0] >  0 }, '<'  => sub { $_[0] <  0 },
);

sub satisfies {
    my ($have, $spec) = @_;
    $spec = 0 unless defined $spec;
    my $h = _ver($have);
    for my $part (split /\s*,\s*/, "$spec") {
        next unless length $part;
        my ($op, $want) = $part =~ /\A\s*(>=|<=|==|!=|>|<)?\s*(\S+)\z/
            or die "bad version spec '$part'\n";
        $op = '>=' unless defined $op;
        return 0 unless $OPS{$op}->($h <=> _ver($want));
    }
    return 1;
}

sub _find_in_inc {
    my ($mod) = @_;
    (my $rel = "$mod.pm") =~ s{::}{/}g;
    for my $dir (@INC) {
        next if ref $dir;
        return 1 if -f "$dir/$rel";
    }
    return 0;
}

sub run {
    my ($class, %o) = @_;
    my $root = $o{root};
    my (@problems, @notes);

    my $reqs;
    if (-f "$root/cpanfile") {
        $reqs = eval {
            PerlLock::CPANfile->parse_file("$root/cpanfile")
                ->requirements(phases => PerlLock::Lock->read_phases("$root/perl.lock"));
        };
        unless ($reqs) { (my $e = $@) =~ s/\s+\z//; push @problems, "cannot parse cpanfile: $e" }
    }
    else { push @problems, 'cpanfile not found' }

    my $lock;
    if (-f "$root/perl.lock") {
        $lock = eval { PerlLock::Lock->read_lock("$root/perl.lock") };
        unless ($lock) { (my $e = $@) =~ s/\s+\z//; push @problems, "invalid perl.lock: $e" }
    }
    else { push @problems, "perl.lock not found; run 'perllock install'" }

    if ($reqs && $lock) {
        my %prov;
        for my $dist (keys %$lock) {
            my $p = $lock->{$dist}{provides} || {};
            $prov{$_} = [ $p->{$_}, $dist ] for keys %$p;
        }
        for my $mod (sort keys %$reqs) {
            my $spec = $reqs->{$mod};
            if ($mod eq 'perl') {
                my $ok = eval { satisfies("$]", $spec) };
                if (!defined $ok) { (my $e = $@) =~ s/\s+\z//; push @problems, "perl: $e" }
                elsif (!$ok)      { push @problems, "perl $spec required, running $]" }
                next;
            }
            if (my $hit = $prov{$mod}) {
                my ($have, $dist) = @$hit;
                my $ok = eval { satisfies($have, $spec) };
                if (!defined $ok) { (my $e = $@) =~ s/\s+\z//; push @problems, "$mod: $e" }
                elsif (!$ok) {
                    my $h = defined $have ? $have : 'undef';
                    push @problems, "$mod $spec required but perl.lock has $h ($dist)";
                }
            }
            elsif (_find_in_inc($mod)) {
                push @notes, "$mod is not in perl.lock; using the system copy (version not checked)";
            }
            else {
                push @problems, "$mod is required but not in perl.lock and not installed";
            }
        }
    }

    if (!-d "$root/local") {
        push @problems, "local/ is missing; run 'perllock install'";
    }
    elsif ($lock) {
        my $inst = eval { PerlLock::Lock->read_installs("$root/local") };
        if ($inst) {
            my %all = map { $_ => 1 } keys %$lock, keys %$inst;
            for my $name (sort keys %all) {
                if (!$lock->{$name}) { push @problems, "$name is installed but not in perl.lock" }
                elsif (!$inst->{$name}) { push @problems, "$name is in perl.lock but not installed" }
                elsif ($inst->{$name}{pathname} ne $lock->{$name}{pathname}) {
                    push @problems, "$name: installed $inst->{$name}{pathname} but perl.lock has $lock->{$name}{pathname}";
                }
            }
        }
        else { (my $e = $@) =~ s/\s+\z//; push @problems, "cannot read local/: $e" }
    }

    return { problems => \@problems, notes => \@notes };
}

1;
