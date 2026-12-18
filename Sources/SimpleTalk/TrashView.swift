import SwiftUI
import TalkCore
import TalkEngine

/// Корзина: записи, удалённые везде; 30 дней до стирания насовсем.
struct TrashView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page("Корзина", subtitle: "Записи стираются насовсем через 30 дней, на телефоне тоже. Звук из чужих папок остаётся на месте.") {
            VStack(alignment: .leading, spacing: 0) {
                if model.trash.isEmpty {
                    EmptyState("Корзина пуста", "Удалённые записи лежат здесь 30 дней, их можно вернуть.")
                }
                ForEach(model.trash) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.title(r)).font(Theme.transcript)
                            Text(Theme.when(r.recorded) + (r.trashed.map { ", удалена " + Theme.day($0) } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Вернуть") { model.restore(r.id) }
                        Button("Стереть сейчас", role: .destructive) { model.purge(r.id) }
                    }
                    .padding(.vertical, 8)
                    Divider().opacity(0.5)
                }
            }
        }
    }
}
