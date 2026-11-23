import Foundation
import SwiftProtobuf

enum OTLPProtobuf {
    struct UnknownSignal: Error {}

    private typealias Attribute = Opentelemetry_Proto_Common_V1_KeyValue
    private typealias Metric = Opentelemetry_Proto_Metrics_V1_Metric
    private typealias NumberPoint = Opentelemetry_Proto_Metrics_V1_NumberDataPoint

    static func decode(_ data: Data, path: String) throws -> [TelemetryRecord] {
        switch path {
        case "/v1/traces":
            let request = try Opentelemetry_Proto_Collector_Trace_V1_ExportTraceServiceRequest(serializedBytes: data)
            return request.resourceSpans.flatMap { resource in
                let base = OTLP.dimensions(fields(resource.resource.attributes))
                return resource.scopeSpans.flatMap { scope in
                    scope.spans.map { span in
                        var entry: JSONObject = [
                            "traceId": hex(span.traceID), "spanId": hex(span.spanID), "parentSpanId": hex(span.parentSpanID),
                            "startTimeUnixNano": String(span.startTimeUnixNano), "endTimeUnixNano": String(span.endTimeUnixNano),
                            "attributes": fields(span.attributes),
                            "links": span.links.map { ["traceId": hex($0.traceID), "spanId": hex($0.spanID)] }
                        ]
                        if !span.name.isEmpty { entry["name"] = span.name }
                        if span.hasStatus { entry["status"] = ["code": span.status.code.rawValue] }
                        return OTLP.signalRecord(entry, resource: base, isLog: false)
                    }
                }
            }
        case "/v1/logs":
            let request = try Opentelemetry_Proto_Collector_Logs_V1_ExportLogsServiceRequest(serializedBytes: data)
            return request.resourceLogs.flatMap { resource in
                let base = OTLP.dimensions(fields(resource.resource.attributes))
                return resource.scopeLogs.flatMap { scope in
                    scope.logRecords.map { log in
                        var entry: JSONObject = [
                            "traceId": hex(log.traceID), "spanId": hex(log.spanID), "timeUnixNano": String(log.timeUnixNano),
                            "attributes": fields(log.attributes)
                        ]
                        if !log.eventName.isEmpty { entry["eventName"] = log.eventName }
                        if !log.severityText.isEmpty { entry["severityText"] = log.severityText }
                        if case let .stringValue(body) = log.body.value { entry["body"] = ["stringValue": body] }
                        return OTLP.signalRecord(entry, resource: base, isLog: true)
                    }
                }
            }
        case "/v1/metrics":
            let request = try Opentelemetry_Proto_Collector_Metrics_V1_ExportMetricsServiceRequest(serializedBytes: data)
            return request.resourceMetrics.flatMap { resource in
                let base = OTLP.dimensions(fields(resource.resource.attributes))
                return resource.scopeMetrics.flatMap { scope in
                    let stream = OTLP.metricStream(resource: base, scope: scope.scope.name, version: scope.scope.version,
                                                     hasScopeAttributes: !scope.scope.attributes.isEmpty,
                                                     schemas: [resource.schemaURL, scope.schemaURL])
                    return scope.metrics.flatMap { metricRecords($0, resource: base, stream: stream) }
                }
            }
        default:
            throw UnknownSignal()
        }
    }

    private static func metricRecords(_ metric: Metric, resource: [String: String],
                                      stream: MetricWindow.Stream?) -> [TelemetryRecord] {
        guard !metric.name.isEmpty else { return [] }
        let unit = metric.unit.isEmpty ? nil : metric.unit
        func record(_ point: JSONObject, cumulative: Bool = false, histogram: Bool = false,
                    temporality: MetricWindow.Temporality? = nil, attributeCount: Int? = nil,
                    monotonic: Bool = false) -> TelemetryRecord? {
            OTLP.metricRecord(point, name: metric.name, unit: unit, resource: resource,
                              cumulative: cumulative, histogram: histogram, stream: stream, temporality: temporality,
                              attributeCount: attributeCount, monotonic: monotonic)
        }
        switch metric.data {
        case .gauge(let gauge):
            return gauge.dataPoints.compactMap { record(numberPoint($0)) }
        case .sum(let sum):
            let temporality = MetricWindow.Temporality(rawValue: sum.aggregationTemporality.rawValue)
            return sum.dataPoints.compactMap { point in
                record(numberPoint(point), cumulative: temporality == .cumulative, temporality: temporality,
                       attributeCount: point.attributes.count, monotonic: sum.isMonotonic)
            }
        case .histogram(let histogram):
            return histogram.dataPoints.compactMap { point in
                var payload = pointFields(point.attributes, start: point.startTimeUnixNano, end: point.timeUnixNano, flags: point.flags)
                payload["count"] = String(point.count)
                if point.hasSum { payload["sum"] = point.sum }
                payload["bucketCounts"] = point.bucketCounts.map(String.init)
                payload["explicitBounds"] = point.explicitBounds
                let temporal = MetricWindow.Temporality(rawValue: histogram.aggregationTemporality.rawValue)
                return record(payload, cumulative: temporal == .cumulative, histogram: true, temporality: temporal,
                              attributeCount: point.attributes.count)
            }
        case .exponentialHistogram(let histogram):
            return histogram.dataPoints.compactMap { point in
                var payload = pointFields(point.attributes, start: point.startTimeUnixNano, end: point.timeUnixNano, flags: point.flags)
                payload["count"] = String(point.count)
                if point.hasSum { payload["sum"] = point.sum }
                return record(payload, cumulative: histogram.aggregationTemporality == .cumulative)
            }
        case .summary(let summary):
            return summary.dataPoints.compactMap { point in
                var payload = pointFields(point.attributes, start: point.startTimeUnixNano, end: point.timeUnixNano, flags: point.flags)
                payload["count"] = String(point.count)
                payload["sum"] = point.sum
                return record(payload)
            }
        case nil:
            return []
        }
    }

    private static func numberPoint(_ point: NumberPoint) -> JSONObject {
        var payload = pointFields(point.attributes, start: point.startTimeUnixNano, end: point.timeUnixNano, flags: point.flags)
        switch point.value {
        case .asDouble(let value): payload["asDouble"] = value
        case .asInt(let value): payload["asInt"] = String(value)
        case nil: break
        }
        return payload
    }

    private static func pointFields(_ attributes: [Attribute], start: UInt64, end: UInt64, flags: UInt32) -> JSONObject {
        var point: JSONObject = ["attributes": fields(attributes), "timeUnixNano": String(end), "flags": Int(flags)]
        if start != 0 { point["startTimeUnixNano"] = String(start) }
        return point
    }

    private static func fields(_ attributes: [Attribute]) -> [JSONObject] {
        attributes.compactMap { attribute in
            let value: JSONObject
            switch attribute.value.value {
            case .stringValue(let text): value = ["stringValue": text]
            case .boolValue(let boolean): value = ["boolValue": boolean]
            case .intValue(let integer): value = ["intValue": String(integer)]
            case .doubleValue(let double): value = ["doubleValue": double]
            case .arrayValue(let list) where attribute.key == OTLP.finishReasonsAttribute:
                let items: [JSONObject] = list.values.map { item in
                    guard case .stringValue(let text) = item.value else { return [:] }
                    return ["stringValue": text]
                }
                value = ["arrayValue": ["values": items]]
            default:
                guard OTLP.typedSpanAttributes.contains(attribute.key) else { return nil }
                value = [:]
            }
            return ["key": attribute.key, "value": value]
        }
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    private static func hex(_ bytes: Data) -> String {
        let characters = bytes.flatMap { [hexDigits[Int($0 >> 4)], hexDigits[Int($0 & 15)]] }
        return String(decoding: characters, as: UTF8.self)
    }
}
