use dioxus::prelude::*;

fn main() {
    dioxus::launch(App);
}

#[component]
fn App() -> Element {
    let mut filter = use_signal(|| "Todos");
    let mut search = use_signal(String::new);
    let entries = [
        ("Filmes", "Vídeos"),
        ("Séries", "Vídeos"),
        ("Músicas", "Áudios"),
        ("Podcasts", "Áudios"),
    ];
    let query = search().to_lowercase();
    rsx! {
        style { {include_str!("style.css")} }
        div { class: "shell",
            aside {
                h1 { "Bjorn" }
                div { class: "selected", "Biblioteca" }
                div { "Downloads" }
                div { "Servidores e ajustes" }
            }
            main {
                h2 { "Biblioteca" }
                p { "Dados de demonstração · sem conexão ao servidor" }
                input { r#type: "search", placeholder: "Buscar na biblioteca", value: "{search}", oninput: move |event| search.set(event.value()) }
                div { class: "filters",
                    for choice in ["Todos", "Vídeos", "Áudios", "Downloads"] {
                        button { class: if filter() == choice { "active" } else { "" }, onclick: move |_| filter.set(choice), "{choice}" }
                    }
                }
                section { aria_label: "Itens da biblioteca",
                    for (name, _kind) in entries.iter().filter(|(name, kind)| (filter() == "Todos" || filter() == *kind) && name.to_lowercase().contains(&query)) {
                        div { class: "entry", span { class: "folder", "▸" } span { "{name}" } }
                    }
                }
            }
        }
    }
}
