package com.superconnect.receiver

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.nio.charset.StandardCharsets
import java.util.Collections
import java.util.concurrent.AbstractExecutorService
import java.util.concurrent.Callable
import java.util.concurrent.FutureTask
import java.util.concurrent.RunnableFuture
import java.util.concurrent.TimeUnit

private class RecordingImmediateExecutor : AbstractExecutorService() {
    var cancelCount = 0
        private set

    override fun execute(command: Runnable) = command.run()
    override fun shutdown() = Unit
    override fun shutdownNow(): MutableList<Runnable> = Collections.emptyList<Runnable>().toMutableList()
    override fun isShutdown(): Boolean = false
    override fun isTerminated(): Boolean = false
    override fun awaitTermination(timeout: Long, unit: TimeUnit): Boolean = true

    override fun <T> newTaskFor(callable: Callable<T>): RunnableFuture<T> =
        object : FutureTask<T>(callable) {
            override fun cancel(mayInterruptIfRunning: Boolean): Boolean {
                cancelCount += 1
                return super.cancel(mayInterruptIfRunning)
            }
        }

    override fun <T> newTaskFor(runnable: Runnable, value: T): RunnableFuture<T> =
        object : FutureTask<T>(runnable, value) {
            override fun cancel(mayInterruptIfRunning: Boolean): Boolean {
                cancelCount += 1
                return super.cancel(mayInterruptIfRunning)
            }
        }
}

private class RecordingManualExecutor : AbstractExecutorService() {
    var cancelCount = 0
        private set

    override fun execute(command: Runnable) = Unit
    override fun shutdown() = Unit
    override fun shutdownNow(): MutableList<Runnable> = Collections.emptyList<Runnable>().toMutableList()
    override fun isShutdown(): Boolean = false
    override fun isTerminated(): Boolean = false
    override fun awaitTermination(timeout: Long, unit: TimeUnit): Boolean = true

    override fun <T> newTaskFor(callable: Callable<T>): RunnableFuture<T> =
        object : FutureTask<T>(callable) {
            override fun cancel(mayInterruptIfRunning: Boolean): Boolean {
                cancelCount += 1
                return super.cancel(mayInterruptIfRunning)
            }
        }

    override fun <T> newTaskFor(runnable: Runnable, value: T): RunnableFuture<T> =
        object : FutureTask<T>(runnable, value) {
            override fun cancel(mayInterruptIfRunning: Boolean): Boolean {
                cancelCount += 1
                return super.cancel(mayInterruptIfRunning)
            }
        }
}

private class FakeJsonConnection(
    url: URL,
    private val response: String,
    private val status: Int = 202,
) : HttpURLConnection(url) {
    private val request = ByteArrayOutputStream()

    override fun disconnect() = Unit
    override fun usingProxy(): Boolean = false
    override fun connect() = Unit
    override fun getOutputStream() = request
    override fun getResponseCode(): Int = status
    override fun getContentType(): String = "application/json"
    override fun getInputStream() = ByteArrayInputStream(response.toByteArray(StandardCharsets.UTF_8))
    fun requestBody(): String = request.toString(StandardCharsets.UTF_8.name())
}

private fun configuration() = CommercialActivationConfiguration.create(
    serviceOrigin = "https://license.example",
    issuer = "issuer-v1",
    verificationKeySEC1 = ByteArray(65) { if (it == 0) 4 else 1 },
)!!

private fun response() =
    "{\"contract\":\"SC-EMAIL-ACTIVATION-v1\",\"requestId\":\"em_immediate\"," +
        "\"expiresAtUnixSeconds\":2000000600,\"resendAfterUnixSeconds\":2000000060}"

fun main() {
    val immediate = RecordingImmediateExecutor()
    val immediateClient = CommercialLicenseServiceClient(
        configuration(),
        executor = immediate,
        connectionFactory = { FakeJsonConnection(it, response()) },
    )
    var completed: Result<CommercialEmailCodeResponse>? = null
    immediateClient.requestEmailCode(
        CommercialEmailCodeRequest("person@domain.example"),
        operation = 1,
    ) { completed = it }
    check(completed?.getOrNull()?.requestId == "em_immediate")
    immediateClient.cancel(1)
    check(immediate.cancelCount == 0) { "completed operation remained cancellable" }
    immediateClient.close()

    val manual = RecordingManualExecutor()
    val manualClient = CommercialLicenseServiceClient(
        configuration(),
        executor = manual,
        connectionFactory = { FakeJsonConnection(it, response()) },
    )
    manualClient.requestEmailCode(
        CommercialEmailCodeRequest("person@domain.example"),
        operation = 2,
    ) { error("cancelled operation callback should not run") }
    manualClient.cancel(2)
    check(manual.cancelCount == 1) { "pending operation was not cancelled" }
    manualClient.close()

    var deletionConnection: FakeJsonConnection? = null
    val deletionClient = CommercialLicenseServiceClient(
        configuration(),
        executor = RecordingImmediateExecutor(),
        connectionFactory = { url ->
            FakeJsonConnection(url, "", status = 204).also { deletionConnection = it }
        },
    )
    var deletion: Result<Unit>? = null
    deletionClient.deleteAccount(
        CommercialAccountSession("email-session", 2_000_001_500),
        operation = 3,
    ) { deletion = it }
    check(deletion?.isSuccess == true)
    val connection = checkNotNull(deletionConnection)
    check(connection.url.path == "/v1/account/delete")
    check(connection.requestBody() == "{\"confirm\":true}")
    check(connection.getRequestProperty("Authorization") == "Bearer email-session")
    deletionClient.close()
    println("android commercial license client completion/cancellation race ok")
}
