use puck_core::{
    Error,
    layout::{Dashboard, ModuleInstance, Placement},
    storage::Store,
};
use std::fs;
use uuid::Uuid;

fn note() -> ModuleInstance {
    ModuleInstance {
        id: Uuid::new_v4(),
        kind: "note".into(),
        placement: Placement {
            x: 0,
            y: 0,
            width: 320,
            height: 240,
        },
        settings: Default::default(),
    }
}

#[test]
fn restart_roundtrip_retains_unknown_modules_and_settings() {
    let root = tempfile::tempdir().unwrap();
    let mut item = note();
    item.kind = "future.module".into();
    item.settings
        .insert("custom".into(), serde_json::json!({"value": 42}));
    let mut store = Store::open(root.path()).unwrap();
    store
        .commit(
            0,
            Dashboard {
                modules: vec![item.clone()],
                ..Default::default()
            },
        )
        .unwrap();
    drop(store);
    let reopened = Store::open(root.path()).unwrap();
    assert_eq!(reopened.dashboard().modules, vec![item]);
    assert_eq!(reopened.dashboard().revision, 1);
}

#[test]
fn stale_revision_overlap_and_invalid_size_do_not_change_disk() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    let layout = Dashboard {
        modules: vec![note()],
        ..Default::default()
    };
    store.commit(0, layout.clone()).unwrap();
    let before = fs::read(root.path().join("layout.json")).unwrap();
    assert!(matches!(
        store.commit(0, layout.clone()),
        Err(Error::Conflict(_))
    ));
    let mut bad = layout.clone();
    bad.modules.push(note());
    assert!(store.commit(1, bad).is_err());
    let mut bad = layout;
    bad.modules[0].placement.width = u32::MAX;
    assert!(store.commit(1, bad).is_err());
    assert_eq!(fs::read(root.path().join("layout.json")).unwrap(), before);
}

#[test]
fn corrupt_and_future_layouts_are_not_replaced() {
    for input in [
        "not json",
        r#"{"schema_version":99,"revision":0,"modules":[]}"#,
    ] {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("layout.json");
        fs::write(&path, input).unwrap();
        assert!(Store::open(root.path()).is_err());
        assert_eq!(fs::read_to_string(path).unwrap(), input);
    }
}

#[test]
fn second_writer_is_refused_and_lock_releases_on_exit() {
    let root = tempfile::tempdir().unwrap();
    let store = Store::open(root.path()).unwrap();
    assert!(matches!(Store::open(root.path()), Err(Error::Conflict(_))));
    drop(store);
    assert!(Store::open(root.path()).is_ok());
}

#[test]
fn external_layout_edit_is_preserved() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    fs::write(root.path().join("layout.json"), "outside edit").unwrap();
    assert!(matches!(
        store.commit(0, Dashboard::default()),
        Err(Error::Conflict(_))
    ));
    assert_eq!(
        fs::read_to_string(root.path().join("layout.json")).unwrap(),
        "outside edit"
    );
}

#[test]
fn markdown_conflicts_and_removal_preserve_file() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    let name = store.next_untitled_name().unwrap();
    assert_eq!(name, "Untitled.md");
    store.create_note(&name).unwrap();
    let tile = ModuleInstance::note_tile(&name, note().placement);
    store
        .commit(
            0,
            Dashboard {
                modules: vec![tile],
                ..Default::default()
            },
        )
        .unwrap();
    assert_eq!(store.read_note(&name).unwrap().as_deref(), Some(""));
    store
        .save_note(&name, Some(""), "# Hello\nUnicode: café ☕")
        .unwrap();
    let path = root.path().join("notes").join(&name);
    fs::write(&path, "external version").unwrap();
    assert!(matches!(
        store.save_note(&name, Some("# Hello\nUnicode: café ☕"), "local"),
        Err(Error::Conflict(_))
    ));
    // Removing the tile leaves the note in the collection, still readable.
    store.commit(1, Dashboard::default()).unwrap();
    assert_eq!(fs::read_to_string(&path).unwrap(), "external version");
    assert_eq!(
        store.read_note(&name).unwrap().as_deref(),
        Some("external version")
    );
    assert_eq!(store.list_notes().unwrap()[0].name, name);
    assert!(root.path().join("layout.previous.json").exists());
}

#[test]
fn note_names_are_confined_to_the_notes_folder() {
    let root = tempfile::tempdir().unwrap();
    let store = Store::open(root.path()).unwrap();
    for bad in [
        "../layout.json",
        "sub/dir.md",
        ".hidden.md",
        "notes.txt",
        ".md",
        "",
    ] {
        assert!(store.read_note(bad).is_err(), "{bad}");
        assert!(store.create_note(bad).is_err(), "{bad}");
    }
    store.create_note("Untitled.md").unwrap();
    assert!(matches!(
        store.create_note("Untitled.md"),
        Err(Error::Conflict(_))
    ));
    assert_eq!(store.next_untitled_name().unwrap(), "Untitled 1.md");
    // Staged temp files and non-Markdown files are not listed as notes.
    fs::write(root.path().join("notes/.tmpABC"), "").unwrap();
    fs::write(root.path().join("notes/readme.txt"), "").unwrap();
    let names: Vec<_> = store
        .list_notes()
        .unwrap()
        .into_iter()
        .map(|n| n.name)
        .collect();
    assert_eq!(names, vec!["Untitled.md"]);
}

#[test]
fn legacy_note_tiles_use_their_id_file_and_one_tile_per_note() {
    let legacy = note();
    assert_eq!(legacy.note_name().unwrap(), format!("{}.md", legacy.id));
    let mut layout = Dashboard {
        modules: vec![
            ModuleInstance::note_tile("A.md", note().placement),
            ModuleInstance::note_tile(
                "A.md",
                Placement {
                    x: 400,
                    ..note().placement
                },
            ),
        ],
        ..Default::default()
    };
    assert!(layout.validate().is_err());
    layout.modules[1] =
        ModuleInstance::note_tile("../escape.md", layout.modules[1].placement.clone());
    assert!(layout.validate().is_err());
}

#[test]
fn duplicate_ids_rejected_and_edge_touching_allowed() {
    let item = note();
    let mut second = item.clone();
    second.placement.x = 320;
    let mut layout = Dashboard {
        modules: vec![item, second],
        ..Default::default()
    };
    assert!(layout.validate().is_err());
    layout.modules[1].id = Uuid::new_v4();
    layout.validate().unwrap();
}

#[test]
fn modules_may_be_as_small_as_120_by_100() {
    use puck_core::layout::Placement;
    let fits = Placement {
        x: 0,
        y: 0,
        width: 120,
        height: 100,
    };
    assert!(fits.validate().is_ok());
    let narrow = Placement {
        width: 119,
        ..fits.clone()
    };
    assert!(narrow.validate().is_err());
    let short = Placement { height: 99, ..fits };
    assert!(short.validate().is_err());
}

#[test]
fn strip_widgets_are_added_once_and_a_removed_one_stays_removed() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    let added = store.ensure_setup_tiles().unwrap();
    for kind in [
        "focus_timer",
        "now_playing",
        "mini_browser",
        "system_monitor",
        "calculator",
        "todo",
        "file_shelf",
        "notifications",
        "calendar",
    ] {
        assert!(added.contains(&kind), "{kind} not added: {added:?}");
    }
    // The Calendar shows the time, so a new dashboard gets no separate clock.
    assert!(!added.contains(&"clock"));
    let timer = store
        .dashboard()
        .modules
        .iter()
        .find(|m| m.kind == "focus_timer")
        .unwrap()
        .id;
    let mut next = store.dashboard().clone();
    next.modules.retain(|m| m.id != timer);
    let revision = store.dashboard().revision;
    store.commit(revision, next).unwrap();
    drop(store);
    let mut store = Store::open(root.path()).unwrap();
    assert!(store.ensure_setup_tiles().unwrap().is_empty());
    assert!(
        !store
            .dashboard()
            .modules
            .iter()
            .any(|m| m.kind == "focus_timer")
    );
}

#[test]
fn the_calendar_replaces_the_strips_clock_once() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    let mut clock = note();
    clock.kind = "clock".into();
    store
        .commit(
            0,
            Dashboard {
                modules: vec![clock],
                ..Default::default()
            },
        )
        .unwrap();
    let added = store.ensure_setup_tiles().unwrap();
    assert!(added.contains(&"calendar"));
    let count = |store: &Store, kind: &str| {
        store
            .dashboard()
            .modules
            .iter()
            .filter(|m| m.kind == kind)
            .count()
    };
    assert_eq!(count(&store, "clock"), 0, "the strip's clock made way");
    assert_eq!(count(&store, "calendar"), 1);
    // A clock added afterwards stays: the replacement happens once.
    let mut later = note();
    later.kind = "clock".into();
    later.placement.y = 9000;
    let mut next = store.dashboard().clone();
    next.modules.push(later);
    let revision = store.dashboard().revision;
    store.commit(revision, next).unwrap();
    assert!(store.ensure_setup_tiles().unwrap().is_empty());
    assert_eq!(count(&store, "clock"), 1);
}

/// Most modules may be placed several times; the terminal, the Mini browser and
/// the parked-windows area only once.
#[test]
fn most_modules_may_be_placed_twice_but_not_the_single_ones() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    store.ensure_setup_tiles().unwrap();
    let mut y = 3000;
    for kind in [
        "system_monitor",
        "calculator",
        "todo",
        "file_shelf",
        "clipboard",
        "system_toggles",
    ] {
        let mut next = store.dashboard().clone();
        let mut copy = note();
        copy.kind = kind.into();
        copy.placement.y = y;
        y += 400;
        next.modules.push(copy);
        let revision = store.dashboard().revision;
        store
            .commit(revision, next)
            .unwrap_or_else(|e| panic!("{kind}: {e}"));
    }
    for kind in ["terminal", "mini_browser", "parked_windows"] {
        let mut next = store.dashboard().clone();
        if !next.modules.iter().any(|m| m.kind == kind) {
            let mut first = note();
            first.kind = kind.into();
            first.placement.y = y;
            y += 400;
            next.modules.push(first);
        }
        let mut copy = note();
        copy.kind = kind.into();
        copy.placement.y = y;
        y += 400;
        next.modules.push(copy);
        let revision = store.dashboard().revision;
        let error = store.commit(revision, next).unwrap_err().to_string();
        assert!(
            error.contains("already on the dashboard"),
            "{kind}: {error}"
        );
    }
}

#[test]
fn widget_state_is_saved_apart_from_the_layout_and_checked() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    store.ensure_setup_tiles().unwrap();
    let find = |store: &Store, kind: &str| {
        store
            .dashboard()
            .modules
            .iter()
            .find(|m| m.kind == kind)
            .unwrap()
            .id
    };
    let timer = find(&store, "focus_timer");
    let revision = store.dashboard().revision;
    assert_eq!(store.widget_state(timer).unwrap(), serde_json::json!({}));
    let state =
        serde_json::json!({"version": 1, "phase": "focus", "running": true, "ends_at": 5.0});
    store.save_widget_state(timer, state.clone()).unwrap();
    assert_eq!(store.dashboard().revision, revision, "not a layout change");
    drop(store);
    let mut store = Store::open(root.path()).unwrap();
    assert_eq!(store.widget_state(timer).unwrap(), state);
    // Refused: not an object, too large, a module that is not a widget, an unknown id.
    assert!(
        store
            .save_widget_state(timer, serde_json::json!([1]))
            .is_err()
    );
    let big = serde_json::json!({"x": "a".repeat(5000)});
    assert!(store.save_widget_state(timer, big).is_err());
    let toggles = find(&store, "system_toggles");
    assert!(
        store
            .save_widget_state(toggles, serde_json::json!({}))
            .is_err()
    );
    assert!(store.widget_state(Uuid::new_v4()).is_err());
    assert_eq!(store.widget_state(timer).unwrap(), state);
}

#[test]
fn the_todo_list_is_a_markdown_checklist_that_keeps_other_lines() {
    use puck_core::todo::TodoChange;
    let root = tempfile::tempdir().unwrap();
    let store = Store::open(root.path()).unwrap();
    assert!(store.todo_items().unwrap().is_empty(), "no file: no items");
    store
        .change_todo(
            TodoChange::Add {
                text: "Buy stamps".into(),
            },
            None,
        )
        .unwrap();
    // Written elsewhere: a heading and a plain line around the items.
    let path = root.path().join("todo.md");
    let text = std::fs::read_to_string(&path).unwrap();
    assert_eq!(text, "- [ ] Buy stamps\n");
    std::fs::write(&path, format!("# Errands\n{text}notes stay\n")).unwrap();
    let items = store
        .change_todo(
            TodoChange::Add {
                text: " Call\nthe garage ".into(),
            },
            None,
        )
        .unwrap();
    assert_eq!(items[1].text, "Call the garage");
    store
        .change_todo(
            TodoChange::Done {
                index: 0,
                done: true,
            },
            Some("Buy stamps"),
        )
        .unwrap();
    assert_eq!(
        std::fs::read_to_string(&path).unwrap(),
        "# Errands\n- [x] Buy stamps\n- [ ] Call the garage\nnotes stay\n"
    );
    // The dashboard showed an older list: refused, nothing written.
    let refused = store.change_todo(TodoChange::Delete { index: 1 }, Some("Something else"));
    assert!(refused.is_err());
    store
        .change_todo(
            TodoChange::Edit {
                index: 1,
                text: "Call Sam".into(),
            },
            Some("Call the garage"),
        )
        .unwrap();
    let items = store.change_todo(TodoChange::ClearDone, None).unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].text, "Call Sam");
    assert!(
        store
            .change_todo(TodoChange::Add { text: "  ".into() }, None)
            .is_err()
    );
    assert!(
        store
            .change_todo(TodoChange::Delete { index: 5 }, None)
            .is_err()
    );
}

#[test]
fn the_shelf_keeps_references_and_never_touches_the_files() {
    let root = tempfile::tempdir().unwrap();
    let files = tempfile::tempdir().unwrap();
    let a = files.path().join("report final.pdf");
    std::fs::write(&a, b"pdf").unwrap();
    let folder = files.path().join("photos");
    std::fs::create_dir(&folder).unwrap();
    let store = Store::open(root.path()).unwrap();
    let uri = puck_core::shelf::file_uri(&a);
    assert_eq!(
        store
            .shelf_add(&[uri.clone(), folder.display().to_string()])
            .unwrap(),
        2
    );
    assert_eq!(store.shelf_add(&[uri]).unwrap(), 0, "not shelved twice");
    let items = store.shelf_items();
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].name, "report final.pdf");
    assert_eq!(items[0].kind, "pdf");
    assert_eq!(items[0].size, 3);
    assert!(items[1].is_dir);
    assert!(
        store
            .shelf_add(&[files.path().join("nope").display().to_string()])
            .is_err()
    );
    // Kept across restarts; a file that went away shows as missing.
    drop(store);
    std::fs::remove_file(&a).unwrap();
    let store = Store::open(root.path()).unwrap();
    let items = store.shelf_items();
    assert!(!items[0].exists);
    store.shelf_remove(items[1].id).unwrap();
    assert!(folder.is_dir(), "taking it off the shelf leaves the folder");
    assert!(store.shelf_remove(items[1].id).is_err());
    store.shelf_clear().unwrap();
    assert!(store.shelf_items().is_empty());
}

fn card(slot: u64, x: u32) -> ModuleInstance {
    ModuleInstance::recent_note(
        slot,
        Placement {
            x,
            y: 600,
            width: 240,
            height: 280,
        },
    )
}

fn save(store: &mut Store, modules: Vec<ModuleInstance>) {
    let mut next = store.dashboard().clone();
    next.modules = modules;
    let revision = store.dashboard().revision;
    store.commit(revision, next).unwrap();
}

/// A row of note cards becomes one Notes tile holding them in the same order,
/// once; the order inside follows the tile's stickies.
#[test]
fn a_row_of_note_cards_becomes_one_notes_tile_once() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    // Out of order in the file; the row is left to right 3, 0, 1.
    save(&mut store, vec![card(0, 256), card(3, 0), card(1, 512)]);
    assert_eq!(store.card_order(), [3, 0, 1]);
    assert!(store.ensure_notes_collection().unwrap());
    let modules = &store.dashboard().modules;
    assert_eq!(modules.len(), 1);
    assert_eq!(modules[0].kind, "notes");
    assert_eq!(modules[0].slots(), [3, 0, 1]);
    assert_eq!(
        modules[0].placement,
        Placement {
            x: 0,
            y: 600,
            width: 752,
            height: 280
        }
    );
    assert_eq!(store.card_order(), [3, 0, 1]);
    // Never again: cards added later stay cards.
    let mut later = store.dashboard().modules.clone();
    later.push(card(5, 800));
    later.push(card(6, 1056));
    save(&mut store, later);
    assert!(!store.ensure_notes_collection().unwrap());
    assert_eq!(store.dashboard().modules.len(), 3);
    // The Notes tile counts from its own position, its stickies in their order.
    assert_eq!(store.card_order(), [3, 0, 1, 5, 6]);
}

/// The user's own layout: cards of different heights along the top and one
/// elsewhere. The row becomes a Notes tile as tall as its shortest card; the other stays.
#[test]
fn a_row_of_uneven_cards_merges_and_a_card_elsewhere_stays() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    let at = |slot, x, width, height| {
        let mut c = card(slot, x);
        c.placement.y = 0;
        c.placement.width = width;
        c.placement.height = height;
        c
    };
    let mut apart = card(5, 146);
    apart.placement.y = 751;
    save(
        &mut store,
        vec![
            at(0, 282, 213, 161),
            at(1, 501, 167, 161),
            at(2, 674, 179, 413),
            at(3, 859, 177, 413),
            at(4, 1042, 142, 224),
            apart,
        ],
    );
    let before = store.card_order();
    assert!(store.ensure_notes_collection().unwrap());
    let modules = &store.dashboard().modules;
    let notes = modules.iter().find(|m| m.kind == "notes").unwrap();
    assert_eq!(notes.slots(), [0, 1, 2, 3, 4]);
    assert_eq!(
        notes.placement,
        Placement {
            x: 282,
            y: 0,
            width: 902,
            height: 161
        }
    );
    assert_eq!(
        modules.iter().filter(|m| m.kind == "recent_note").count(),
        1
    );
    assert_eq!(store.card_order(), before);
}

#[test]
fn cards_placed_apart_are_left_as_they_are() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    let mut far = card(1, 900);
    far.placement.y = 0;
    save(&mut store, vec![card(0, 0), far]);
    assert!(!store.ensure_notes_collection().unwrap());
    assert!(
        store
            .dashboard()
            .modules
            .iter()
            .all(|m| m.kind == "recent_note")
    );
}

#[test]
fn a_notes_tile_grows_and_shrinks_and_keeps_within_limits() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    let notes = ModuleInstance::notes(
        &[0, 1, 2],
        Placement {
            x: 0,
            y: 0,
            width: 760,
            height: 280,
        },
    );
    let id = notes.id;
    save(&mut store, vec![notes, card(3, 0)]);
    // A card elsewhere uses place 3, so the new stickies take 4 and 5.
    let mut moved = store.dashboard().modules.clone();
    moved[1].placement.y = 400;
    save(&mut store, moved);
    let revision = store.dashboard().revision;
    store.set_notes_count(revision, id, 5).unwrap();
    assert_eq!(store.dashboard().modules[0].slots(), [0, 1, 2, 4, 5]);
    let revision = store.dashboard().revision;
    store.set_notes_count(revision, id, 2).unwrap();
    assert_eq!(store.dashboard().modules[0].slots(), [0, 1]);
    let revision = store.dashboard().revision;
    assert!(store.set_notes_count(revision, id, 0).is_err());
    assert!(store.set_notes_count(revision, id, 13).is_err());
    // Two tiles may not share a place.
    let mut twice = store.dashboard().modules.clone();
    twice.push(ModuleInstance::notes(
        &[1],
        Placement {
            x: 0,
            y: 800,
            width: 240,
            height: 280,
        },
    ));
    let mut next = store.dashboard().clone();
    next.modules = twice;
    assert!(store.commit(revision, next).is_err());
}

/// The parked-windows area is added once; removed, it stays removed.
#[test]
fn a_removed_parked_area_is_not_added_again() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    assert!(store.ensure_parked_area().unwrap());
    assert!(!store.ensure_parked_area().unwrap());
    let mut next = store.dashboard().clone();
    next.modules.retain(|m| m.kind != "parked_windows");
    let revision = store.dashboard().revision;
    store.commit(revision, next).unwrap();
    drop(store);
    let mut store = Store::open(root.path()).unwrap();
    assert!(!store.ensure_parked_area().unwrap());
    assert!(
        !store
            .dashboard()
            .modules
            .iter()
            .any(|m| m.kind == "parked_windows")
    );
}

/// One fewer than the stickies on
/// the dashboard, counting a Notes tile's stickies and single cards alike.
#[test]
fn all_stickies_but_one_can_hold_a_pinned_note() {
    let root = tempfile::tempdir().unwrap();
    let mut store = Store::open(root.path()).unwrap();
    let notes = ModuleInstance::notes(
        &[0, 1, 2, 3, 4, 5, 6],
        Placement {
            x: 0,
            y: 0,
            width: 1200,
            height: 280,
        },
    );
    let id = notes.id;
    // Seven stickies in the tile and one single card: eight in all, seven pins.
    let mut single = card(7, 0);
    single.placement.y = 400;
    save(&mut store, vec![notes, single]);
    assert_eq!(store.pin_limit(), 7);
    let names: Vec<String> = (0..8).map(|i| format!("Pinned {i}.md")).collect();
    for name in &names {
        store.create_note(name).unwrap();
    }
    for name in &names[..7] {
        store.pin_note(name, true).unwrap();
    }
    let refused = store.pin_note(&names[7], true).unwrap_err().to_string();
    assert!(
        refused.contains("8 stickies") && refused.contains("up to 7"),
        "{refused}"
    );
    // Fewer stickies: the first pinned keep cards, one card stays free, nothing is unpinned.
    let revision = store.dashboard().revision;
    store.set_notes_count(revision, id, 2).unwrap();
    assert_eq!(store.pin_limit(), 2);
    let cards = store.card_notes().unwrap();
    let pinned_on_cards = names[..7]
        .iter()
        .filter(|n| cards.values().any(|c| c == *n))
        .count();
    assert_eq!(pinned_on_cards, 2);
    assert_eq!(store.notes_meta().pinned.len(), 7);
    // One sticky: no pins at all.
    let revision = store.dashboard().revision;
    store.set_notes_count(revision, id, 1).unwrap();
    let mut only = store.dashboard().modules.clone();
    only.retain(|m| m.id == id);
    save(&mut store, only);
    assert_eq!(store.pin_limit(), 0);
    let refused = store
        .pin_note(&names[0], false)
        .and_then(|_| store.pin_note(&names[0], true));
    assert!(refused.is_err());
}
