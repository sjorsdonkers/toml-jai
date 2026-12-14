#import "Basic";
Toml :: #import, file "../module.jai";
Value :: Toml.Value;

Mode :: enum { SLOW; FAST; }
Config :: struct { mode: Mode; count: int; }

// Write an integer for a consumer that only supports fast mode.
// Delegating Config to reflection keeps the custom handler for its Mode field.
write_only :: () {
    custom_to_value :: (config: Config) -> ok:=false, value:Value=.{} {
        ok, value := Toml.default_type_to_value(config);
        return ok, value;
    }
    custom_to_value :: (mode: Mode) -> ok:=false, value:Value=.{} {
        if mode == .SLOW return;
        return true, .{kind=.INT, int_value=11};
    }
    ok, text := Toml.type_to_string(Config.{mode=.FAST, count=3});
    assert(ok && text == "mode=11\ncount=3\n", "%", text);
    // The builder and Value APIs use the same handlers as type_to_string.
    builder: String_Builder;
    ok = Toml.type_to_builder(*builder, Config.{mode=.FAST, count=3});
    assert(ok && builder_to_string(*builder) == text);

    ok=, value := Toml.type_to_value(Mode.FAST);
    assert(ok && value.kind == .INT && value.int_value == 11);
    // A rejected value fails the conversion. It cannot fall back to "SLOW".
    failed := Toml.type_to_string(Config.{});
    assert(!failed);
    failed = Toml.type_to_value(Mode.SLOW);
    assert(!failed);
    plain, c := Toml.string_to_type("mode='SLOW'\ncount=1", Config);
    assert(plain && c.mode == .SLOW && c.count == 1);
}

// Import the integer representation but keep the default string representation on export.
read_only :: () {
    custom_from_value :: (v: Value, p: *Config, name:string, parent:string) -> ok:=false {
        return Toml.default_value_to_type(v, p.*, name, parent);
    }
    custom_from_value :: (v: Value, p: *Mode, name: string, parent: string) -> ok:=false {
        if parent assert(parent == "Config" && name == "mode");
        if v.kind != .INT || v.int_value != 11 return;
        p.* = .FAST;
        return true;
    }
    ok, c := Toml.string_to_type("mode=11\ncount=2", Config,, toml=.{index_threshold=1});
    assert(ok && c.mode == .FAST && c.count == 2);
    ok=, mode := Toml.value_to_type(.{kind=.INT, int_value=11}, Mode);
    assert(ok && mode == .FAST);
    failed := Toml.string_to_type("mode='FAST'\ncount=2", Config);
    assert(!failed);
    plain, text := Toml.type_to_string(c);
    assert(plain && text == "mode=\"FAST\"\ncount=2\n", "%", text);
}

// Another caller can write the same configuration as a Boolean flag.
write_boolean :: () {
    custom_to_value :: (mode: Mode) -> ok:=false, value:Value=.{} {
        return true, .{kind=.BOOL, bool_value=mode == .FAST};
    }
    ok, text := Toml.type_to_string(Config.{mode=.FAST, count=3});
    assert(ok && text == "mode=true\ncount=3\n", "%", text);
}

// A qualified import lets us choose individual groups. "using Toml" includes them all.
library_handlers :: () {
    Event :: struct { date: Toml.Date; }
    event := Event.{date=.{year=2026, month=12, day=14}};

    // Without Date_Handlers a Date is an ordinary struct.
    ok, plain := Toml.type_to_string(event);
    assert(ok && plain == "date={year=2026, month=12, day=14}\n", "%", plain);

    {
        using Toml.Date_Handlers;
        ok, text := Toml.type_to_string(event);
        assert(ok && text == "date=2026-12-14\n", "%", text);
        read, result := Toml.string_to_type(text, Event);
        assert(read && result.date.year == 2026 && result.date.month == 12 && result.date.day == 14);
        assert(Toml.string_to_type(plain, Event)); // Table input also works.
        assert(!Toml.string_to_type("date=12:01:02", Event));

        // A concrete overload takes precedence over the imported Date writer.
        {
            custom_to_value :: (day: Toml.Date) -> ok:=false, value:Value=.{} {
                return true, .{kind=.INT, int_value=day.year};
            }
            written, year := Toml.type_to_string(result);
            assert(written && year == "date=2026\n", "%", year);
        }
    }

    {
        using Toml.Value_Handlers;
        read, value := Toml.string_to_type("day=2026-12-14", Value);
        assert(read && value.table[0].value.kind == .DATETIME);
        written, text := Toml.type_to_string(value);
        assert(written && text == "day=2026-12-14\n", "%", text);
    }

    {
        using Toml.Format_Handlers;
        Year :: struct { year: FormatInt; }
        written, text := Toml.type_to_string(Year.{year=.{value=event.date.year, base=16}});
        assert(written && text == "year=7ea\n", "%", text);
    }
}

// A conversion that Jai permits for a procedure argument can lose fields or array metadata.
exact_handlers :: () {
    using Toml.Date_Handlers;
    Stamp :: struct { #as using date: Toml.Date; id: int; }
    Event :: struct { stamp: Stamp; }
    event := Event.{stamp=.{date=.{year=2026, month=1, day=10}, id=42}};
    ok, text := Toml.type_to_string(event);
    assert(ok && text == "stamp={year=2026, month=1, day=10, id=42}\n", "%", text);
    read, result := Toml.string_to_type(text, Event);
    assert(read && result.stamp.id == 42 && result.stamp.year == 2026);

    {
        custom_to_value :: (stamp: Stamp) -> ok:=false, v:Value=.{} {
            return true, .{kind=.INT, int_value=stamp.id};
        }
        ok, text = Toml.type_to_string(event);
        assert(ok && text == "stamp=42\n", "%", text);
    }

    {
        custom_to_value :: (n: int) -> ok:=false, v:Value=.{} {
            if n != 1 return;
            return true, .{kind=.STRING, string_value="one"};
        }
        custom_from_value :: (v: Value, n: *int, name:string, parent:string) -> ok:=false {
            if v.kind != .STRING || v.string_value != "one" return;
            n.* = 1;
            return true;
        }
        Numbers :: struct { small: u8; medium: s32; large: int; }
        ok, text = Toml.type_to_string(Numbers.{small=2, medium=3, large=1});
        assert(ok && text == "small=2\nmedium=3\nlarge=\"one\"\n", "%", text);
        read=, numbers := Toml.string_to_type(text, Numbers);
        assert(read && numbers.small == 2 && numbers.medium == 3 && numbers.large == 1);
    }

    {
        custom_to_value :: (bytes: []u8) -> ok:=false, v:Value=.{} {
            return true, .{kind=.STRING, string_value=cast(string, bytes)};
        }
        custom_from_value :: (v: Value, bytes: *[]u8, name:string, parent:string) -> ok:=false {
            if v.kind != .STRING return;
            bytes.* = array_copy(cast([]u8, v.string_value));
            return true;
        }
        Bytes :: struct { view: []u8; fixed: [2]u8; dynamic: [..]u8; }
        bytes: Bytes;
        bytes.fixed = .[65, 66];
        bytes.view = bytes.fixed;
        array_add(*bytes.dynamic, 67, 68);
        ok, text = Toml.type_to_string(bytes);
        assert(ok && text == "view=\"AB\"\nfixed=[65, 66]\ndynamic=[67, 68]\n", "%", text);
        read=, decoded := Toml.string_to_type(text, Bytes);
        assert(read && decoded.view.count == 2 && decoded.view[0] == 65 && decoded.fixed[1] == 66);
        assert(decoded.dynamic.count == 2 && decoded.dynamic.allocated >= 2);
        array_add(*decoded.dynamic, 69);
        assert(decoded.dynamic[1] == 68 && decoded.dynamic[2] == 69);
    }
}

// #type,isa inherits handlers up to the first #type,distinct boundary.
variant_handlers :: () {
    Base :: struct { n: int; }
    Child :: #type,isa Base;
    Grandchild :: #type,isa Child;
    Distinct :: #type,distinct Base;
    Family :: struct { base: Base; child: Child; grandchild: Grandchild; distinct: Distinct; }

    custom_to_value :: (b: Base) -> ok:=false, v:Value=.{} {
        return true, .{kind=.INT, int_value=1};
    }
    custom_to_value :: (c: Child) -> ok:=false, v:Value=.{} {
        return true, .{kind=.INT, int_value=2};
    }
    custom_from_value :: (v: Value, b: *Base, name:string, parent:string) -> ok:=false {
        if v.kind != .INT || v.int_value != 1 return;
        b.n = 1;
        return true;
    }
    custom_from_value :: (v: Value, c: *Child, name:string, parent:string) -> ok:=false {
        if v.kind != .INT || v.int_value != 2 return;
        c.n = 2;
        return true;
    }
    // Jai ranks conversions from *Grandchild to *Child and *Base equally.
    // Resolve the tie explicitly and let reflection visit Child.
    custom_from_value :: (v: Value, g: *Grandchild, name:string, parent:string) -> ok:=false {
        return Toml.default_value_to_type(v, g.*, name, parent);
    }

    family: Family;
    family.distinct.n = 7;
    ok, text := Toml.type_to_string(family);
    assert(ok && text == "base=1\nchild=2\ngrandchild=2\ndistinct.n=7\n", "%", text);
    read, f := Toml.string_to_type(text, Family);
    assert(read && f.base.n == 1 && f.child.n == 2 && f.grandchild.n == 2 && f.distinct.n == 7);

    {
        // A distinct type can still define its own representation.
        custom_to_value :: (d: Distinct) -> ok:=false, v:Value=.{} {
            return true, .{kind=.INT, int_value=d.n};
        }
        custom_from_value :: (v: Value, d: *Distinct, name:string, parent:string) -> ok:=false {
            if v.kind != .INT return;
            d.n = v.int_value;
            return true;
        }
        ok=, value := Toml.type_to_value(f.distinct);
        assert(ok && value.kind == .INT && value.int_value == 7);
        read=, d := Toml.value_to_type(value, Distinct);
        assert(read && d.n == 7);
    }

    {
        // Pointer writers can have the same ambiguity. Delegate to follow the pointer.
        custom_to_value :: (b: *Base) -> ok:=false, v:Value=.{} { return false; }
        custom_to_value :: (c: *Child) -> ok:=false, v:Value=.{} { return false; }
        custom_to_value :: (g: *Grandchild) -> ok:=false, v:Value=.{} {
            ok, value := Toml.default_type_to_value(g);
            return ok, value;
        }
        ok=, value := Toml.type_to_value(*f.grandchild);
        assert(ok && value.kind == .INT && value.int_value == 2);
    }

    {
        // A generic reader can specialize directly on a variant.
        Name :: #type,isa string;
        Path :: #type,isa Name;
        custom_from_value :: (v: Value, p: *$T/Type.[Name, Path], name:string, parent:string) -> ok:=false {
            if v.kind != .STRING return;
            p.* = cast(T, sprint("%/%", ifx T == Path then "path" else "name", v.string_value));
            return true;
        }
        read=, path := Toml.value_to_type(.{kind=.STRING, string_value="file"}, Path);
        assert(read && path == "path/file");
    }
}

// Tagged unions work without importing a handler group.
union_member_notes :: () {
    Choice :: union tag: enum { A; B; } {
        .A,, number: int = 42; @short
        .B,, label: string = ---;
    }
    written, text := Toml.type_to_string(Choice.{});
    assert(written && text == "number=42\n", "%", text);
    read, choice := Toml.string_to_type("label='hello'", Choice);
    assert(read && choice.tag == .B && choice.label == "hello");

    // Rename a key without changing the member indices used by the tag bindings.
    modified_info :: (info: *Type_Info_Struct) -> result:*Type_Info_Struct=null {
        if info != type_info(Choice) return Toml.modify_type_info_cached(info);
        modified := New(Type_Info_Struct, false);
        modified.* = info.*;
        modified.members = array_copy(info.members);
        for *modified.members if array_find(it.notes, "short") it.name = "n";
        return modified;
    }

    cfg := context.toml;
    cfg.modify_type_info = modified_info;
    written, text = Toml.type_to_string(Choice.{tag=.A, number=17},, toml=cfg);
    assert(written && text == "n=17\n", "%", text);
    read, choice = Toml.string_to_type(text, Choice,, toml=cfg);
    assert(read && choice.tag == .A && choice.number == 17);
}

main :: () {
    exact_handlers();
    variant_handlers();
    library_handlers();
    union_member_notes();
    write_only();
    read_only();
    write_boolean();

    // Outside those scopes the library still reads and writes enum names.
    ok, text := Toml.type_to_string(Config.{});
    assert(ok && text == "mode=\"SLOW\"\ncount=0\n", "%", text);
    read, c := Toml.string_to_type(text, Config);
    assert(read && c.mode == .SLOW);
}
