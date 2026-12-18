import SwiftUI
import Charts

struct ThermalReading {
    let time: Date
    let cpu: Double
    let gpu: Double
    let battery: Double
}

struct TemperatureHistory: View {
    let readings: [ThermalReading]
    let includeBattery: Bool
    @Environment(\.colorScheme) private var scheme

    private struct Sample: Identifiable {
        let time: Date
        let degrees: Double
        let sensor: String
        let segment: Int
        var id: String { "\(sensor)-\(time.timeIntervalSinceReferenceDate)" }
    }

    private var lines: [Sample] {
        var output: [Sample] = []
        let fields: [(String, KeyPath<ThermalReading, Double>)] =
            [("CPU", \.cpu), ("GPU", \.gpu), ("电池", \.battery)]
        for (name, key) in fields.prefix(includeBattery ? 3 : 2) {
            var previous: Date?
            var segment = 0
            for reading in readings {
                let value = reading[keyPath: key]
                guard value > 0, value.isFinite else { previous = nil; continue }
                if reading.time.timeIntervalSince(previous ?? .distantPast) > 12 { segment += 1 }
                output.append(Sample(time: reading.time, degrees: value, sensor: name, segment: segment))
                previous = reading.time
            }
        }
        return output
    }

    var body: some View {
        let samples = lines
        let end = readings.last?.time ?? Date()
        let start = max(readings.first?.time ?? end, end.addingTimeInterval(-300))
        let ceiling = max(80.0, ceil(((samples.map(\.degrees).max() ?? 79) + 1) / 10) * 10)
        let floorValue = max(0.0, min(20.0, floor((samples.map(\.degrees).min() ?? 20) / 10) * 10))
        let colors: [Color] = [PowerStyle.mint(scheme), .blue, .orange]
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("温度趋势").font(.headline)
                Text("近 5 分钟 · °C").foregroundStyle(.secondary).font(.callout)
                Spacer()
                ForEach(Array(["CPU", "GPU", "电池"].prefix(includeBattery ? 3 : 2).enumerated()), id: \.offset) { i, sensor in
                    HStack(spacing: 5) {
                        Circle().fill(colors[i]).frame(width: 7, height: 7)
                        Text(sensor).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Chart(samples) { sample in
                LineMark(x: .value("时间", sample.time), y: .value("温度", sample.degrees),
                         series: .value("分段", "\(sample.sensor)-\(sample.segment)"))
                    .foregroundStyle(by: .value("传感器", sample.sensor))
                    .lineStyle(StrokeStyle(lineWidth: 1.8, lineJoin: .round))
            }.chartForegroundStyleScale(domain: ["CPU", "GPU", "电池"], range: colors)
                .chartLegend(.hidden)
                .chartYScale(domain: floorValue...ceiling)
                .chartYAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .chartXScale(domain: min(start, end.addingTimeInterval(-30))...end)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour().minute().second())
                    }
                }
                .frame(height: 98)
                .overlay {
                    if samples.isEmpty || readings.count < 2 {
                        Text("等待连续温度读数…").font(.callout).foregroundStyle(.secondary)
                    }
                }
        }.padding(16).powerSurface()
    }
}
