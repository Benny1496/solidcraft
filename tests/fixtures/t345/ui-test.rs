    #[test]
    fn workspace_redo_keeps_model_and_drawing_histories_separate() {
        let mut h = Harness::new();
        let drawing = drawing_with_a_view(&mut h);
        crate::workspace::enter(&mut h.app, "design").unwrap();
        assert!(!active(&h.app));
        assert_eq!(h.app.session.open_drawing, drawing, "leaving Drawing keeps the drawing open");
        h.app.run("solid.box", serde_json::json!({"length":5,"width":5,"height":5})).unwrap();
        let features = h.app.session.doc.features.len();
        crate::workspace::enter(&mut h.app, "drawing").unwrap();
        assert_eq!(h.app.session.open_drawing, drawing, "the same drawing");
        let views = |h: &Harness| h.app.session.drawing("test").unwrap().views.len();
        assert_eq!(views(&h), 1);
        h.app.run("edit.undo", serde_json::json!({})).unwrap();
        assert_eq!(views(&h), 0, "undo in Drawing takes back the drawing's step");
        assert_eq!(h.app.session.doc.features.len(), features, "and not the model's");
        crate::workspace::enter(&mut h.app, "render").unwrap();
        assert_eq!(h.app.session.open_drawing, drawing, "Render leaves Drawing the same way");
        crate::workspace::enter(&mut h.app, "design").unwrap();
        h.app.run("edit.undo", serde_json::json!({})).unwrap();
        assert_eq!(h.app.session.doc.features.len(), features - 1, "undo in Design takes back the model's step");
        assert_eq!(views(&h), 0, "and leaves the drawing's alone");
        h.app.run("edit.redo", serde_json::json!({})).unwrap();
        assert_eq!(h.app.session.doc.features.len(), features);
        assert_eq!(views(&h), 0);
        crate::workspace::enter(&mut h.app, "drawing").unwrap();
        h.app.run("edit.redo", serde_json::json!({})).unwrap();
        assert_eq!(views(&h), 1);
        assert_eq!(h.app.session.doc.features.len(), features);
        assert_eq!(h.app.session.open_drawing, drawing);
    }
