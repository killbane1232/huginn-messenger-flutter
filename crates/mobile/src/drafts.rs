//! Unsent text, quotes and selections belong only to the current process.
//! The complete account identity and chat ID scope every draft.
use super::*;
use std::path::Path;

#[derive(Default)]
pub(super) struct Draft {
    text: SharedString,
    files: Vec<PathBuf>,
    reply: SharedString,
    title: SharedString,
}

pub(super) struct Batch {
    caption: SharedString,
    total: usize,
    stopping: bool,
}

fn name(path: &Path) -> String {
    path.file_name()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned()
}

fn available(path: &Path) -> bool {
    path.is_file() && std::fs::File::open(path).is_ok()
}

impl App {
    fn scope(&self, chat: &str) -> (String, String) {
        (field(&self.view.me, "peer_key").to_owned(), chat.to_owned())
    }
    pub(super) fn save_draft(&mut self) {
        let u = &self.ui;
        if u.get_active().is_empty() || self.editing.is_some() {
            return;
        }
        let d = Draft {
            text: u.get_draft(),
            files: std::mem::take(&mut self.files),
            reply: u.get_reply(),
            title: u.get_reply_title(),
        };
        if !d.text.is_empty() || !d.files.is_empty() || !d.reply.is_empty() {
            self.drafts.insert(self.scope(&u.get_active()), d);
        }
    }
    pub(super) fn forget_draft(&mut self, chat: &str) {
        self.drafts.remove(&self.scope(chat));
    }
    pub(super) fn restore(&mut self) {
        let u = &self.ui;
        self.editing = None;
        u.set_editing("".into());
        let d = self
            .drafts
            .remove(&self.scope(&u.get_active()))
            .unwrap_or_default();
        u.set_draft(d.text);
        u.set_reply(d.reply);
        u.set_reply_title(d.title);
        self.files = d.files;
        self.show_files();
    }
    pub(super) fn show_files(&self) {
        let u = &self.ui;
        u.set_file_name(match self.files.as_slice() {
            [] => SharedString::default(),
            [one] => name(one).into(),
            many => format!("Файлов: {}", many.len()).into(),
        });
        u.set_attachments(model(self.files.iter().enumerate().map(|(index, path)| {
            let mut title = name(path);
            if !available(path) {
                title.push_str(" · Недоступен");
            }
            choice(&index.to_string(), &title)
        })));
    }
    pub(super) fn pick(&mut self, import: bool) -> Result<()> {
        ensure!(self.picker.is_none(), "Дождитесь завершения выбора");
        ensure!(import || self.editing.is_none(), "Завершите редактирование");
        platform::pick(!import)?;
        // Ignore late picker results if the user moved to a different
        // account, screen or conversation while the provider copied files.
        self.picker = Some((
            self.scope(&self.ui.get_active()),
            self.ui.get_page(),
            import,
        ));
        Ok(())
    }
    pub(super) fn finish_pick(&mut self, files: Vec<PathBuf>, failures: usize) -> Result<()> {
        let Some((scope, page, import)) = self.picker.take() else {
            return Ok(());
        };
        if scope != self.scope(&self.ui.get_active()) || page != self.ui.get_page() {
            return Ok(());
        }
        if import {
            ensure!(files.len() <= 1, "Выберите один файл настроек");
            if let Some(file) = files.first() {
                ensure!(
                    file.metadata()?.len() <= 65536,
                    "Слишком большой файл настроек"
                );
                let c: Connection = settings::read(file)?.context("Файл не найден")?;
                c.config()?;
                self.set_connection(&c);
                self.ui
                    .set_notice("Проверьте параметры перед подключением".into());
            }
        } else if self.editing.is_none() && self.ui.get_page() == "chat" {
            self.files.extend(files);
            self.show_files();
        }
        if failures > 0 {
            self.ui
                .set_notice(format!("Не удалось добавить файлов: {failures}").into());
        }
        Ok(())
    }
    #[cfg(test)]
    pub(super) fn picked(&mut self, path: PathBuf) -> Result<()> {
        self.picker = Some((self.scope(&self.ui.get_active()), self.ui.get_page(), false));
        self.finish_pick(vec![path], 0)
    }
    pub(super) fn begin_batch(&mut self) -> Result<()> {
        ensure!(self.picker.is_none(), "Дождитесь копирования файлов");
        self.show_files();
        ensure!(
            self.files.iter().all(|p| available(p)),
            "Удалите недоступные файлы или проверьте их ещё раз"
        );
        self.batch = Some(Batch {
            caption: self.ui.get_draft(),
            total: self.files.len(),
            stopping: false,
        });
        self.next_file()
    }
    pub(super) fn stop_batch(&mut self) {
        if let Some(batch) = self.batch.as_mut() {
            batch.stopping = true;
            self.ui
                .set_batch_progress("Остановка после текущего файла…".into());
        }
    }
    fn next_file(&mut self) -> Result<()> {
        let batch = self.batch.as_ref().context("Нет вложений")?;
        let path = self.files.first().context("Нет файлов")?;
        let index = batch.total - self.files.len() + 1;
        self.ui.set_batch_progress(
            format!("Подготовка {index}/{} · {}", batch.total, name(path)).into(),
        );
        self.submit(Command::Send {
            chat: self.ui.get_active().into(),
            body: batch.caption.to_string(),
            file: path.to_string_lossy().into_owned(),
            reply: self.ui.get_reply().into(),
            edit: String::new(),
            revision: 0,
            version: String::new(),
            sticker: false,
        })
    }
    pub(super) fn end_batch(&mut self) {
        self.batch = None;
        self.ui.set_batch_progress("".into());
    }
    pub(super) fn sent(&mut self) {
        let Some(batch) = &self.batch else {
            self.restore();
            return;
        };
        // One persisted message per file, including messages saved for retry.
        // On rejection keep the current file and every unprocessed selection.
        self.files.remove(0);
        self.show_files();
        if self.files.is_empty() {
            if self.ui.get_draft() == batch.caption {
                self.ui.set_draft("".into());
            }
            self.ui.set_reply("".into());
            self.ui.set_reply_title("".into());
        } else if !batch.stopping {
            match self.next_file() {
                Ok(()) => return,
                Err(e) => self.display_error(e),
            }
        }
        self.end_batch();
    }
}
